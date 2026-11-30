{-# LANGUAGE NoImplicitPrelude #-}
{-# LANGUAGE OverloadedStrings #-}

module Ollama.Native
  ( versionEndpoint, copyEndpoint, createEndpoint
  , ServerVersion (..)
  , CopyRequest (..)
  , CopyStatus (..)
  , encodeCopy
  , decodeCopy
  , decodeVersion
  , Transfer (..)
  , CreateConfig
  , parseCreateConfig
  , Progress (..)
  , decodeProgress
  , encodeCreate
  , encodeTransfer
  , completeProgress
  , transferEndpoint
  ) where

import Prelude
  ( Bool (True), Either (Left, Right), Eq, Maybe (Just, Nothing), Show, String, const, either, elem, fail
  , fmap, id, mapM_, mod, otherwise, pure, show, traverse, ($), (.), (++), (-), (<>), (==), (/=), (&&), (||)
  , (>=), (<=), (<$), (<$>), (<*>), (=<<)
  )

import Control.Monad (when)
import Data.Aeson (Encoding, Key, Object, Value (String), encode, object, toEncoding, withArray, withObject, withText, (.:), (.=))
import qualified Data.Aeson.Key as Key (toText)
import qualified Data.Aeson.KeyMap as KeyMap (mapMaybe, toList, traverseWithKey)
import Data.Aeson.Types (JSONPathElement (Key), Parser, parseJSON, (<?>))
import Data.ByteString (ByteString)
import qualified Data.ByteString as BS (drop, dropEnd, null)
import qualified Data.ByteString.Char8 as Char8 (all, readInt64)
import qualified Data.ByteString.Lazy as LBS (ByteString, fromStrict, length, take)
import Data.Foldable (traverse_)
import Data.Int (Int64)
import Data.Text (Text)
import qualified Data.Text as Text (filter, length, null, span, strip, toCaseFold)
import Ollama.Internal.ExactJSON (JSONStep (..), rewriteExactObject, validateWireValues)
import Ollama.JSON (jsonSpace, optionalField)
import Ollama.BlobDigest (blobDigestText, parseBlobDigest)
import Ollama.Reply (FixedFields (..), Reply, ReplyDecoder, decodeReply, nonnegative, optional)
import Ollama.Model (Model, modelText)
import Ollama.Internal.JSONEndpoint (JSONEndpoint, getJSON, postJSON)

versionEndpoint, copyEndpoint, createEndpoint :: JSONEndpoint
versionEndpoint = getJSON "/api/version"
copyEndpoint = postJSON "/api/copy"
createEndpoint = postJSON "/api/create"

newtype ServerVersion = ServerVersion Text
  deriving (Eq, Show)

decodeVersion :: ReplyDecoder ServerVersion
decodeVersion = decodeReply (FixedFields ["version"] []) (fmap ServerVersion . (.: "version"))

data CopyRequest = CopyRequest Model Model
  deriving (Eq, Show)

newtype CopyStatus = CopyStatus Text
  deriving (Eq, Show)

encodeCopy :: CopyRequest -> LBS.ByteString
encodeCopy (CopyRequest source destination) =
  encode (object ["source" .= modelText source, "destination" .= modelText destination])

decodeCopy :: ByteString -> Either String (Either Text (Maybe (Reply CopyStatus)))
decodeCopy bytes
  | BS.null bytes = Right (Right Nothing)
  | otherwise = fmap (fmap Just) (decodeReply fields (fmap CopyStatus . (.: "status")) bytes)
  where
    fields = FixedFields ["status"] []

data Transfer = Pull | Push
  deriving (Eq, Show)

data Progress = Progress
  { progressStatus :: Text
  , progressDigest :: Maybe Text
  , progressTotal :: Maybe Int64
  , progressCompleted :: Maybe Int64
  }
  deriving (Eq, Show)

decodeProgress :: ReplyDecoder Progress
decodeProgress = decodeReply (FixedFields ["status", "digest", "total", "completed"] []) $ \fields -> do
  status <- fields .: "status"
  when (Text.null (Text.strip status)) (fail "missing lifecycle status")
  Progress status <$> optional fields "digest"
    <*> (traverse nonnegative =<< optional fields "total")
    <*> (traverse nonnegative =<< optional fields "completed")

completeProgress :: Progress -> Bool
completeProgress = (== "success") . progressStatus

transferEndpoint :: Transfer -> JSONEndpoint
transferEndpoint Pull = postJSON "/api/pull"
transferEndpoint Push = postJSON "/api/push"

encodeTransfer :: Model -> Maybe Bool -> Bool -> LBS.ByteString
encodeTransfer model streaming insecure =
  encode $ object $ ["model" .= modelText model]
    ++ optionalField "stream" streaming ++ ["insecure" .= True | insecure]

-- Only the blob-reference maps are re-encoded. Other options retain their
-- original JSON representation, including nested number spellings.
newtype CreateConfig = CreateConfig ByteString
  deriving (Eq, Show)

parseCreateConfig :: ByteString -> Either String CreateConfig
parseCreateConfig bytes = do
  checked <- rewriteExactObject validate bytes
  validateWireValues indexPath validateIndex checked
  let interior = BS.dropEnd 1 (BS.drop 1 checked)
  pure (CreateConfig (if Char8.all jsonSpace interior then "" else interior))
  where
    validate fields = KeyMap.mapMaybe id <$> KeyMap.traverseWithKey validateOption fields

validateOption :: Key -> Value -> Parser (Maybe Encoding)
validateOption key value
  | key `elem` strings = unchanged (withText "creation option" (const (pure ())) value)
  | key `elem` ["files", "draft_files"] = Just . toEncoding <$> fileReferences
  | key `elem` ["parameters", "info"] = unchanged (withObject "creation options" (const (pure ())) value)
  | key `elem` ["capabilities", "list"] = unchanged stringList
  | key == "license" = case value of
      String _ -> pure Nothing
      _ -> unchanged stringList
  | key == "messages" = unchanged (withArray "creation messages" (mapM_ validateMessage) value)
  | otherwise = fail ("unsupported creation option " ++ show key)
  where
    strings = ["from", "template", "system", "quantize", "draft_quantize", "renderer", "parser", "requires", "remote_host"]
    unchanged result = Nothing <$ result
    stringList = parseJSON value :: Parser [Text]
    fileReferences = withObject "blob references" (traverse canonicalDigest) value
    canonicalDigest = withText "blob digest" (either fail (pure . blobDigestText) . parseBlobDigest)

validateMessage :: Value -> Parser ()
validateMessage = withObject "creation message" $ \fields -> do
  _ <- fields .: "role" :: Parser Text
  validateMessageFields validateField fields
  where
    validateField key
      | key `elem` ["role", "content", "thinking", "tool_name", "tool_call_id"] = stringField
      | key == "images" = withArray "creation images" (traverse_ (withText "image data" validateImage))
      | key == "tool_calls" = withArray "creation tool calls" (traverse_ validateToolCall)
      | otherwise = const (pure ())

validateToolCall :: Value -> Parser ()
validateToolCall = withObject "creation tool call" (validateMessageFields validateField)
  where
    validateField "id" = stringField
    validateField "function" = withObject "tool call function" (validateMessageFields validateFunctionField)
    validateField _ = const (pure ())

    validateFunctionField "name" = stringField
    validateFunctionField "arguments" = withObject "tool call arguments" (const (pure ()))
    validateFunctionField _ = const (pure ())

validateMessageFields :: (Text -> Value -> Parser ()) -> Object -> Parser ()
validateMessageFields validate = traverse_ check . KeyMap.toList
  where
    check (key, value) = validate (foldField key) value <?> Key key

-- Go's struct decoder also binds case-insensitive spellings of field names.
foldField :: Key -> Text
foldField = Text.toCaseFold . Key.toText

stringField :: Value -> Parser ()
stringField = withText "string" (const (pure ()))

indexPath :: [JSONStep]
indexPath = [Member (== "messages"), Elements, field "tool_calls", Elements, field "function", field "index"]
  where
    field name = Member ((== name) . foldField)

validateIndex :: ByteString -> Either String ()
validateIndex bytes = case Char8.readInt64 bytes of
  Just (_, rest) | BS.null rest -> Right ()
  _ -> Left "creation tool-call function index must be a signed 64-bit JSON integer"

-- Go's standard base64 decoder ignores CR and LF and permits empty data.
-- Verify the alphabet and final quartet without allocating decoded image bytes.
validateImage :: Text -> Parser ()
validateImage text = when (quartet /= expectedQuartet) (fail "invalid base64 creation image")
  where
    (digits, padding) = Text.span base64Digit (Text.filter (\c -> c /= '\r' && c /= '\n') text)
    quartet = Text.length digits `mod` 4
    expectedQuartet = case padding of
      "" -> 0
      "=" -> 3
      "==" -> 2
      _ -> -1
    base64Digit c = (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z')
      || (c >= '0' && c <= '9') || c == '+' || c == '/'

encodeCreate :: Model -> Maybe Bool -> CreateConfig -> LBS.ByteString
encodeCreate model streaming (CreateConfig fields)
  | BS.null fields = header
  | otherwise = LBS.take (LBS.length header - 1) header <> "," <> LBS.fromStrict fields <> "}"
  where
    header = encode (object (["model" .= modelText model] ++ optionalField "stream" streaming))

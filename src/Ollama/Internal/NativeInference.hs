{-# LANGUAGE NoImplicitPrelude #-}
{-# LANGUAGE OverloadedStrings #-}

module Ollama.Internal.NativeInference (encodeChat, encodeGenerate, decodeChat, decodeGenerate) where

import Data.Aeson (Key, Object, Value, withObject, (.:), (.:!))
import Data.Aeson.Decoding.ByteString (bsToTokens)
import Data.Aeson.Decoding.Tokens (Tokens (TkText))
import qualified Data.Aeson.Encoding as Encoding (Encoding, Series, encodingToLazyByteString, list, pair, pairs)
import qualified Data.Aeson.KeyMap as KeyMap (member)
import Data.Aeson.Types (Parser, parseEither)
import Data.ByteString (ByteString)
import qualified Data.ByteString as BS (copy, drop, length, take)
import qualified Data.ByteString.Base64 as Base64 (encode)
import qualified Data.ByteString.Char8 as Char8 (dropWhile, uncons)
import qualified Data.ByteString.Lazy as LBS (ByteString)
import Data.Maybe (fromMaybe)
import Data.Scientific (toRealFloat)
import Data.Text (Text)
import Data.Text.Encoding (decodeUtf8)
import Ollama.GenerationFields (field, formatField, keepAliveField, optional, optionsField, probabilityFields)
import Ollama.Internal.CheckedJSON (checkStructure)
import Ollama.Internal.ExactJSON (decodeExact)
import Ollama.JSON (jsonSpace, objectEncoding, validateObject)
import Ollama.Native.Contracts
  ( ChatInput, ChatOptions (..), ChatPart (..), GenerateInput, GenerateOptions (..), GeneratePart (..)
  , InferenceOptions (..), Logprob (..), Message (..), Metrics (..), ProtocolError (..)
  , Role (..), ThinkSetting (..), TokenProbability (..), ToolCall (..), ToolDefinition (..), ToolResultRef (..)
  , chatInputFields, generateInputFields, modelText, nonEmptyTextValue
  )
import qualified Ollama.Reply as Reply (nonnegative, optional)
import Prelude
  ( Bool (True), Double, Either (Left, Right), Maybe (Just, Nothing), String
  , any, either, fail, foldMap, isInfinite, map, maybe, mempty, not, otherwise, pure, reverse, traverse
  , ($), (&&), (||), (.), (==), (>), (-), (<>), (<$>), (<*>), (=<<), (>>=)
  )

encodeChat :: Bool -> ChatInput -> LBS.ByteString
encodeChat streaming input = jsonObject $
  field "model" (modelText model)
  <> Encoding.pair "messages" (Encoding.list encodeMessage messages)
  <> field "stream" streaming
  <> encodeInferenceOptions (chatInferenceOptions options)
  <> arrayField "tools" encodeTool (chatTools options)
  where
    (model, messages, options) = chatInputFields input

encodeGenerate :: Bool -> GenerateInput -> LBS.ByteString
encodeGenerate streaming input = jsonObject $
  field "model" (modelText model)
  <> field "prompt" prompt
  <> (if generateRaw options == Just True then mempty else field "system" system)
  <> field "stream" streaming
  <> encodeInferenceOptions (generateInferenceOptions options)
  <> optional "raw" (generateRaw options)
  <> optional "suffix" (generateSuffix options)
  <> encodeImages (generateImages options)
  where
    (model, prompt, system, options) = generateInputFields input

jsonObject :: Encoding.Series -> LBS.ByteString
jsonObject = Encoding.encodingToLazyByteString . Encoding.pairs

encodeInferenceOptions :: InferenceOptions -> Encoding.Series
encodeInferenceOptions options =
  foldMap thinkField (inferenceThinking options)
  <> foldMap formatField (inferenceFormat options)
  <> foldMap keepAliveField (inferenceKeepAlive options)
  <> foldMap optionsField (inferenceModelOptions options)
  <> foldMap probabilityFields (inferenceLogprobs options)
  where
    thinkField UseModelDefault = field "think" (Nothing :: Maybe Bool)
    thinkField (ThinkEnabled enabled) = field "think" enabled
    thinkField (ThinkAt level) = field "think" (nonEmptyTextValue level)

encodeMessage :: Message -> Encoding.Encoding
encodeMessage message = Encoding.pairs $
  field "role" (roleText (messageRole message))
  <> field "content" (messageContent message)
  <> optional "thinking" (messageThinking message)
  <> encodeImages (messageImages message)
  <> arrayField "tool_calls" encodeToolCall (messageToolCalls message)
  <> foldMap encodeToolResult (messageToolResult message)
  where
    encodeToolResult ref = optional "tool_name" (resultToolName ref) <> optional "tool_call_id" (resultToolCallId ref)

encodeImages :: [ByteString] -> Encoding.Series
encodeImages [] = mempty
encodeImages images = field "images" (map (decodeUtf8 . Base64.encode) images)

arrayField :: Key -> (a -> Encoding.Encoding) -> [a] -> Encoding.Series
arrayField _ _ [] = mempty
arrayField key encode items = Encoding.pair key (Encoding.list encode items)

roleText :: Role -> Text
roleText System = "system"
roleText User = "user"
roleText Assistant = "assistant"
roleText Tool = "tool"
roleText (OtherRole role) = role

parseRole :: Text -> Role
parseRole "system" = System
parseRole "user" = User
parseRole "assistant" = Assistant
parseRole "tool" = Tool
parseRole role = OtherRole role

encodeTool :: ToolDefinition -> Encoding.Encoding
encodeTool tool = Encoding.pairs $
  field "type" ("function" :: Text)
  <> Encoding.pair "function" (Encoding.pairs $
    field "name" (nonEmptyTextValue (toolName tool))
    <> optional "description" (toolDescription tool)
    <> Encoding.pair "parameters" (objectEncoding (toolParameters tool)))

encodeToolCall :: ToolCall -> Encoding.Encoding
encodeToolCall call = Encoding.pairs $
  optional "id" (toolCallId call)
  <> Encoding.pair "function" (Encoding.pairs $
    optional "index" (toolCallIndex call)
    <> field "name" (toolCallName call)
    <> Encoding.pair "arguments" (objectEncoding (toolCallArguments call)))

decodeChat :: Bool -> ByteString -> Either ProtocolError (ChatPart, Maybe Metrics)
decodeChat includeLogprobs bytes = decodeInference ["message"] parsePart bytes
  where
    parsePart fields done = do
      probabilities <- responseLogprobs includeLogprobs fields
      if done && not (KeyMap.member "message" fields)
        then pure (ChatPart Assistant "" Nothing [] Nothing probabilities)
        else fields .: "message" >>= withObject "chat message" (parseMessage probabilities)
    parseMessage probabilities fields = ChatPart
      <$> (parseRole <$> fields .: "role")
      <*> (fromMaybe "" <$> fields .:! "content")
      <*> fields .:! "thinking"
      <*> parseToolCalls (requiredMember "message" bytes) fields
      <*> parseToolResult fields
      <*> pure probabilities

decodeGenerate :: Bool -> ByteString -> Either ProtocolError (GeneratePart, Maybe Metrics)
decodeGenerate includeLogprobs bytes =
  decodeInference ["response", "thinking", "tool_calls", "context"] parsePart bytes
  where
    parsePart fields done = GeneratePart
      <$> (if done then fromMaybe "" <$> fields .:! "response" else fields .: "response")
      <*> fields .:! "thinking"
      <*> parseToolCalls (Right bytes) fields
      <*> responseLogprobs includeLogprobs fields

decodeInference :: [Key] -> (Object -> Bool -> Parser part) -> ByteString
  -> Either ProtocolError (part, Maybe Metrics)
decodeInference partKeys parsePart bytes = do
  value <- malformed (decodeExact bytes)
  result <- malformed (parseEither (withObject "inference response" parseResponse) value)
  either (Left . ProviderError) Right result
  where
    parseResponse fields
      | KeyMap.member "error" fields =
          if any (\key -> KeyMap.member key fields) (partKeys <> responseKeys)
            then fail "Ollama error object contains inference fields"
            else Left <$> fields .: "error"
      | otherwise = do
          done <- fields .: "done"
          part <- parsePart fields done
          metrics <- if done then Just <$> parseMetrics fields else pure Nothing
          pure (Right (part, metrics))
    malformed = either (Left . MalformedResponse) Right

responseKeys :: [Key]
responseKeys =
  [ "done", "done_reason", "model", "created_at", "logprobs", "total_duration", "load_duration"
  , "prompt_eval_count", "prompt_eval_cached_count", "prompt_eval_duration", "eval_count", "eval_duration"
  ]

parseMetrics :: Object -> Parser Metrics
parseMetrics fields = Metrics
  <$> fields .:! "model"
  <*> fields .:! "created_at"
  <*> fields .:! "done_reason"
  <*> nonnegative "total_duration"
  <*> nonnegative "load_duration"
  <*> nonnegative "prompt_eval_count"
  <*> nonnegative "prompt_eval_cached_count"
  <*> nonnegative "prompt_eval_duration"
  <*> nonnegative "eval_count"
  <*> nonnegative "eval_duration"
  where
    nonnegative key = traverse Reply.nonnegative =<< Reply.optional fields key

responseLogprobs :: Bool -> Object -> Parser [Logprob]
responseLogprobs requested fields
  | requested = traverse (withObject "token logprobs" parseLogprob) =<< listField fields "logprobs"
  | otherwise = pure []
  where
    parseLogprob record = Logprob <$> token record
      <*> (traverse (withObject "alternative token" token) =<< listField record "top_logprobs")
    token record = do
      text <- record .: "token"
      probability <- record .: "logprob"
      if probability > 0 || isInfinite (toRealFloat probability :: Double)
        then fail "expected a finite nonpositive log probability"
        else TokenProbability text probability <$> record .:! "bytes"

listField :: Object -> Key -> Parser [Value]
listField fields key = fromMaybe [] <$> fields .:! key

parseToolResult :: Object -> Parser (Maybe ToolResultRef)
parseToolResult fields = do
  name <- fields .:! "tool_name"
  callId <- fields .:! "tool_call_id"
  case (name, callId) of
    (Nothing, Nothing) -> pure Nothing
    _ -> pure (Just (ToolResultRef name callId))

parseToolCalls :: Either String ByteString -> Object -> Parser [ToolCall]
parseToolCalls raw fields
  | KeyMap.member "tool_calls" fields = do
      calls <- either fail pure (raw >>= requiredMember "tool_calls" >>= rawArrayItems)
      traverse parseToolCall calls
  | otherwise = pure []

parseToolCall :: ByteString -> Parser ToolCall
parseToolCall bytes = do
  value <- either fail pure (decodeExact bytes)
  parseCall value
  where
    parseCall = withObject "tool call" $ \fields -> do
      callId <- fields .:! "id"
      fields .: "function" >>= withObject "tool function" (parseFunction callId)
    parseFunction callId fields = do
      index <- fields .:! "index"
      name <- fields .: "name"
      arguments <- either fail pure $ do
        function <- requiredMember "function" bytes
        raw <- requiredMember "arguments" function
        validateObject (BS.copy raw)
      pure (ToolCall callId index name arguments)

requiredMember :: Text -> ByteString -> Either String ByteString
requiredMember key input = rawMember key input >>= maybe (Left "missing expected JSON member") Right

-- The record has already passed checked JSON decoding. Walk the original
-- slices to keep argument order and numeric spelling through chat history.
rawMember :: Text -> ByteString -> Either String (Maybe ByteString)
rawMember wanted bytes = case Char8.uncons (skipSpace bytes) of
  Just ('{', fields) -> findMember fields
  _ -> Left "expected an object"
  where
    findMember fields
      | Just ('}', _) <- Char8.uncons (skipSpace fields) = Right Nothing
      | TkText key afterKey <- bsToTokens (skipSpace fields) = do
          let value = skipSpace (BS.drop 1 (skipSpace afterKey))
          suffix <- checkStructure (bsToTokens value)
          if key == wanted
            then Right (Just (rawSlice value suffix))
            else case Char8.uncons (skipSpace suffix) of
              Just (',', next) -> findMember next
              _ -> Right Nothing
      | otherwise = Left "expected an object member"

rawArrayItems :: ByteString -> Either String [ByteString]
rawArrayItems bytes = case Char8.uncons (skipSpace bytes) of
  Just ('[', items) -> walk [] items
  _ -> Left "expected a tool call array"
  where
    walk found bytesLeft = case Char8.uncons item of
      Just (']', _) -> Right (reverse found)
      _ -> do
        suffix <- checkStructure (bsToTokens item)
        let raw = rawSlice item suffix
        case Char8.uncons (skipSpace suffix) of
          Just (',', next) -> walk (raw : found) next
          Just (']', _) -> Right (reverse (raw : found))
          _ -> Left "expected a tool call array delimiter"
      where
        item = skipSpace bytesLeft

skipSpace :: ByteString -> ByteString
skipSpace = Char8.dropWhile jsonSpace

rawSlice :: ByteString -> ByteString -> ByteString
rawSlice start suffix = BS.take (BS.length start - BS.length suffix) start

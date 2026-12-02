{-# LANGUAGE NoImplicitPrelude #-}
{-# LANGUAGE OverloadedStrings #-}

module Ollama.Internal.NativeInference
  ( encodeChat, encodeGenerate, decodeChat, decodeGenerate, decodeChatReply, decodeGenerateReply
  ) where

import Control.Monad (unless, when)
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
import Data.Int (Int64)
import Data.Maybe (fromMaybe)
import Data.Scientific (coefficient, toRealFloat)
import Data.Text (Text)
import qualified Data.Text as Text (all, breakOn, drop, isPrefixOf, isSuffixOf, length, null, span, take, unpack)
import Data.Text.Encoding (decodeUtf8)
import Data.Time
  ( LocalTime (localTimeOfDay), TimeOfDay (todSec), ZonedTime (ZonedTime)
  , addDays, localTimeToUTC, toGregorian, utc, utctDay, utctDayTime
  )
import Data.Time.Format.ISO8601
  ( calendarFormat, localTimeFormat, parseFormatExtension, timeOfDayFormat, withUTCDesignator, zonedTimeFormat )
import Ollama.GenerationFields (field, formatField, keepAliveField, optional, optionsField, probabilityFields)
import Ollama.Internal.CheckedJSON (checkStructure)
import Ollama.Internal.ExactJSON (decodeExact)
import Ollama.JSON (jsonSpace, objectEncoding, validateObject)
import Ollama.Native.Contracts
  ( ChatInput, ChatOptions (..), ChatPart (..), GenerateInput, GenerateOptions (..), GeneratePart (..)
  , InferenceControls (..), InferenceOptions (..), InferenceReply (..)
  , Logprob (..), Message (..), Metrics (..), NativeToolDefinition (..), NativeToolFunction (..)
  , NonEmptyText, ProtocolError (..)
  , Role (..), ThinkSetting (..), TokenProbability (..), ToolCall (..), ToolDefinition (..), ToolResultRef (..)
  , chatInputFields, generateInputFields, modelText, nonEmptyTextValue
  )
import qualified Ollama.Reply as Reply (nonnegative, optional)
import Prelude
  ( Bool (True), Double, Either (Left, Right), Maybe (Just, Nothing), String
  , any, either, fail, foldMap, isInfinite, map, maybe, mempty, not, otherwise, pure, reverse, snd, traverse
  , ($), (&&), (||), (.), (==), (/=), (>), (>=), (<=), (-), (<>), (<$>), (<*>), (=<<), (>>=)
  )

encodeChat :: Bool -> InferenceControls -> Maybe [NativeToolDefinition] -> ChatInput -> LBS.ByteString
encodeChat streaming controls tools input = jsonObject $
  field "model" (modelText model)
  <> Encoding.pair "messages" (Encoding.list encodeMessage messages)
  <> field "stream" streaming
  <> foldMap thinkField (inferenceThinking inference)
  <> encodeInferenceOptions inference
  <> maybe (arrayField "tools" encodeTool (chatTools options))
       (Encoding.pair "tools" . Encoding.list encodeNativeTool) tools
  <> encodeControls controls
  where
    (model, messages, options) = chatInputFields input
    inference = chatInferenceOptions options

encodeGenerate :: Bool -> InferenceControls -> Maybe NonEmptyText -> Maybe [Int64] -> GenerateInput -> LBS.ByteString
encodeGenerate streaming controls template context input = jsonObject $
  field "model" (modelText model)
  <> field "prompt" prompt
  <> optional "suffix" (generateSuffix options)
  <> encodeImages (generateImages options)
  <> (if generateRaw options == Just True then mempty else field "system" system)
  <> foldMap thinkField (inferenceThinking inference)
  <> field "stream" streaming
  <> optional "raw" (generateRaw options)
  <> encodeInferenceOptions inference
  <> encodeControls controls
  <> optional "template" (nonEmptyTextValue <$> template)
  <> optional "context" context
  where
    (model, prompt, system, options) = generateInputFields input
    inference = generateInferenceOptions options

encodeControls :: InferenceControls -> Encoding.Series
encodeControls controls =
  optional "runner" (nonEmptyTextValue <$> inferenceRunner controls)
  <> optional "truncate" (inferenceTruncate controls)
  <> optional "shift" (inferenceShift controls)

jsonObject :: Encoding.Series -> LBS.ByteString
jsonObject = Encoding.encodingToLazyByteString . Encoding.pairs

encodeInferenceOptions :: InferenceOptions -> Encoding.Series
encodeInferenceOptions options =
  foldMap formatField (inferenceFormat options)
  <> foldMap keepAliveField (inferenceKeepAlive options)
  <> foldMap optionsField (inferenceModelOptions options)
  <> foldMap probabilityFields (inferenceLogprobs options)

thinkField :: ThinkSetting -> Encoding.Series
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
encodeTool tool = encodeNativeTool (NativeToolDefinition "function" Nothing (Just function))
  where
    function = NativeToolFunction (Just (nonEmptyTextValue (toolName tool)))
      (toolDescription tool) (Just (toolParameters tool))

encodeNativeTool :: NativeToolDefinition -> Encoding.Encoding
encodeNativeTool declaration = Encoding.pairs $
  field "type" (nativeToolType declaration)
  <> optional "items" (nativeToolItems declaration)
  <> foldMap encodeNativeToolFunction (nativeToolFunction declaration)

encodeNativeToolFunction :: NativeToolFunction -> Encoding.Series
encodeNativeToolFunction function = Encoding.pair "function" (Encoding.pairs $
  optional "name" (nativeToolFunctionName function)
  <> optional "description" (nativeToolFunctionDescription function)
  <> foldMap (Encoding.pair "parameters" . objectEncoding) (nativeToolFunctionParameters function))

encodeToolCall :: ToolCall -> Encoding.Encoding
encodeToolCall call = Encoding.pairs $
  optional "id" (toolCallId call)
  <> Encoding.pair "function" (Encoding.pairs $
    optional "index" (toolCallIndex call)
    <> field "name" (toolCallName call)
    <> Encoding.pair "arguments" (objectEncoding (toolCallArguments call)))

decodeChat :: Bool -> ByteString -> Either ProtocolError (ChatPart, Maybe Metrics)
decodeChat = decodeChatWith [] (\_ -> pure)

decodeChatReply :: Bool -> ByteString -> Either ProtocolError (InferenceReply ChatPart, Maybe Metrics)
decodeChatReply = decodeChatWith remoteKeys parseRemote

decodeChatWith :: [Key] -> (Object -> ChatPart -> Parser a) -> Bool -> ByteString
  -> Either ProtocolError (a, Maybe Metrics)
decodeChatWith extraKeys project includeLogprobs bytes =
  decodeInference (["message", "model", "created_at"] <> successKeys <> extraKeys) parseResponse bytes
  where
    parseResponse fields = do
      done <- fields .: "done"
      part <- project fields =<< parsePart fields done
      metrics <- if done then Just <$> parseMetrics (.:! "created_at") fields else pure Nothing
      pure (part, metrics)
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
decodeGenerate = decodeGenerateWith [] (\_ -> pure) (\_ -> pure)

decodeGenerateReply :: Bool -> ByteString
  -> Either ProtocolError (InferenceReply GeneratePart, Maybe (Metrics, Maybe [Int64]))
decodeGenerateReply = decodeGenerateWith remoteKeys parseRemote $ \fields metrics ->
  (,) metrics <$> Reply.optional fields "context"

decodeGenerateWith :: [Key] -> (Object -> GeneratePart -> Parser a) -> (Object -> Metrics -> Parser terminal)
  -> Bool -> ByteString -> Either ProtocolError (a, Maybe terminal)
decodeGenerateWith extraKeys project complete includeLogprobs bytes =
  -- Model and creation time may accompany an error as envelope context.
  decodeInference (["response", "thinking", "tool_calls", "context"] <> successKeys <> extraKeys) parseResponse bytes
  where
    parseResponse fields = do
      done <- fields .: "done"
      part <- project fields =<< parsePart fields done
      metrics <- parseMetrics parseCreatedAt fields
      terminal <- if done then Just <$> complete fields metrics else pure Nothing
      pure (part, terminal)
    parseCreatedAt fields = traverse parseGenerateTimestamp =<< fields .:! "created_at"
    parsePart fields done = GeneratePart
      -- The prepared API has always accepted omitted text on terminal records.
      <$> (if done then fromMaybe "" <$> fields .:! "response" else fields .: "response")
      <*> fields .:! "thinking"
      <*> parseToolCalls (Right bytes) fields
      <*> responseLogprobs includeLogprobs fields

remoteKeys :: [Key]
remoteKeys = ["remote_model", "remote_host"]

parseRemote :: Object -> a -> Parser (InferenceReply a)
parseRemote fields part = InferenceReply part
  <$> fields .:! "model" <*> fields .:! "created_at"
  <*> fields .:! "remote_model" <*> fields .:! "remote_host"

parseGenerateTimestamp :: Text -> Parser Text
parseGenerateTimestamp timestamp = do
  let (whole, decimalAndOffset) = Text.span (\c -> c /= '.' && c /= ',') timestamp
  -- A signed extended date and clock with a numeric offset fits in 26 characters.
  unless (Text.length whole <= 26) (fail "invalid created_at timestamp")
  bounded <- if Text.null decimalAndOffset
    then pure whole
    else do
      let (digits, offset) = Text.span (\c -> '0' <= c && c <= '9') (Text.drop 1 decimalAndOffset)
      unless (not (Text.null digits) && Text.length offset <= 6) (fail "invalid created_at timestamp")
      when (Text.isPrefixOf "T24" (snd (Text.breakOn "T" whole))) $
        unless (Text.all (== '0') digits) (fail "invalid created_at end-of-day fraction")
      -- The calendar parser uses picosecond precision and backtracks over digits.
      pure (whole <> "." <> Text.take 12 digits <> offset)
  let calendarInput = Text.unpack bounded
  -- The calendar parser converts offsets without checking their component ranges.
  case reverse calendarInput of
    m2 : m1 : ':' : h2 : h1 : sign : _ | offsetSign sign -> checkOffset [h1, h2] [m1, m2]
    m2 : m1 : h2 : h1 : sign : _ | offsetSign sign -> checkOffset [h1, h2] [m1, m2]
    h2 : h1 : sign : _ | offsetSign sign -> checkOffset [h1, h2] "00"
    _ -> pure ()
  ZonedTime local zone <- if Text.isSuffixOf "Z" bounded
    then (\time -> ZonedTime time utc) <$> parseFormatExtension utcLocal calendarInput
    else parseFormatExtension zoned calendarInput
  when (todSec (localTimeOfDay local) >= 60) $ do
    let instant = localTimeToUTC zone local
        (_, _, nextDayOfMonth) = toGregorian (addDays 1 (utctDay instant))
    -- Only the last UTC minute can produce a seconds-since-midnight value of 86400 or more.
    unless (utctDayTime instant >= 86400 && nextDayOfMonth == 1) (fail "invalid created_at leap second")
  pure timestamp
  where
    offsetSign sign = sign == '+' || sign == '-'
    checkOffset :: String -> String -> Parser ()
    checkOffset hours minutes =
      unless (hours <= "23" && minutes <= "59") (fail "invalid created_at time zone offset")
    utcLocal format = withUTCDesignator (localTimeFormat (calendarFormat format) (timeOfDayFormat format))
    zoned format = zonedTimeFormat (calendarFormat format) (timeOfDayFormat format) format

decodeInference :: [Key] -> (Object -> Parser a) -> ByteString -> Either ProtocolError a
decodeInference conflictingKeys parseSuccess bytes = do
  value <- malformed (decodeExact bytes)
  result <- malformed (parseEither (withObject "inference response" parseResponse) value)
  either (Left . ProviderError) Right result
  where
    parseResponse fields
      | KeyMap.member "error" fields =
          if any (\key -> KeyMap.member key fields) conflictingKeys
            then fail "Ollama error object contains inference fields"
            else Left <$> fields .: "error"
      | otherwise = Right <$> parseSuccess fields
    malformed = either (Left . MalformedResponse) Right

successKeys :: [Key]
successKeys =
  [ "done", "done_reason", "logprobs", "total_duration", "load_duration"
  , "prompt_eval_count", "prompt_eval_cached_count", "prompt_eval_duration", "eval_count", "eval_duration"
  ]

parseMetrics :: (Object -> Parser (Maybe Text)) -> Object -> Parser Metrics
parseMetrics parseCreatedAt fields = Metrics
  <$> fields .:! "model"
  <*> parseCreatedAt fields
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
      if coefficient probability > 0 || isInfinite (toRealFloat probability :: Double)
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

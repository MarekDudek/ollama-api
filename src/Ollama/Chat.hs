{-# LANGUAGE NoImplicitPrelude #-}
{-# LANGUAGE OverloadedStrings #-}

module Ollama.Chat
  ( ChatMessage (..)
  , ChatRequest (..)
  , mkChatRequest
  , encodeChatRequest
  , chatEndpoint
  , chatMethod
  , chatPath
  , chatContentType
  , chatSuccessStatus
  , ChatResponse (..)
  , ChatChunk (..)
  , decodeChatResponse
  , ChatIncomplete (..)
  , validateChatCompletion
  ) where

import Prelude
  ( Bool (True), Either (Left, Right), Eq, Int, Maybe (Nothing, Just), Show, String
  , any, fail, maybe, mempty, not, null, pure, ($), (.), (==), (&&), (||), (<>), (<$>), (<*>), (>>=)
  )
import Data.Aeson (Value, withObject, (.:), (.:!))
import qualified Data.Aeson.Encoding as Encoding (Series, encodingToLazyByteString, list, pair, pairs)
import qualified Data.Aeson.KeyMap as KeyMap (member)
import Data.Aeson.Types (Parser, parseEither)
import Data.ByteString (ByteString)
import qualified Data.ByteString.Lazy as LBS (ByteString)
import Data.Maybe (fromMaybe)
import Data.Text (Text)
import Ollama.GenerationFields
  ( KeepAlive, Logprob, Logprobs, RequestFormat, ResponseMetadata
  , field, formatField, keepAliveField, optional, optionsField
  , parseLogprobs, parseMetadata, probabilityFields
  )
import Ollama.Internal.CheckedJSON (decodeChecked)
import Ollama.Internal.JSONEndpoint
  (JSONEndpoint, endpointMethod, endpointPath, endpointContentType, endpointSuccessStatus, postJSON)
import Ollama.JSON (CheckedObject)
import Ollama.Model (Model, modelText)

chatEndpoint :: JSONEndpoint
chatEndpoint = postJSON "/api/chat"

chatMethod, chatPath, chatContentType :: ByteString
chatMethod = endpointMethod chatEndpoint
chatPath = endpointPath chatEndpoint
chatContentType = endpointContentType chatEndpoint

chatSuccessStatus :: Int
chatSuccessStatus = endpointSuccessStatus chatEndpoint

data ChatMessage
  = SystemMessage Text
  | UserMessage Text [Text]
  | AssistantMessage Text
  deriving (Eq, Show)

data ChatRequest = ChatRequest
  { chatModel :: Model
  , chatMessages :: [ChatMessage]
  , chatStream :: Bool
  , chatThink :: Maybe Bool
  , chatFormat :: Maybe RequestFormat
  , chatKeepAlive :: Maybe KeepAlive
  , chatOptions :: Maybe CheckedObject
  , chatLogprobs :: Maybe Logprobs
  }

mkChatRequest :: Model -> [ChatMessage] -> Bool -> ChatRequest
mkChatRequest model messages streaming = ChatRequest model messages streaming
  Nothing Nothing Nothing Nothing Nothing

encodeChatRequest :: ChatRequest -> LBS.ByteString
encodeChatRequest request = Encoding.encodingToLazyByteString $ Encoding.pairs $
  field "model" (modelText (chatModel request))
  <> Encoding.pair "messages" (Encoding.list encodeMessage (chatMessages request))
  <> field "stream" (chatStream request)
  <> optional "think" (chatThink request)
  <> maybe mempty formatField (chatFormat request)
  <> maybe mempty keepAliveField (chatKeepAlive request)
  <> maybe mempty optionsField (chatOptions request)
  <> maybe mempty probabilityFields (chatLogprobs request)
  where
    encodeMessage message = Encoding.pairs $ case message of
      SystemMessage content -> role "system" content
      UserMessage content images -> role "user" content
        <> (if null images then mempty else field "images" images)
      AssistantMessage content -> role "assistant" content
    role :: Text -> Text -> Encoding.Series
    role name = (field "role" name <>) . field "content"

data ChatResponse = ChatReply ChatChunk | ChatProviderError Text
  deriving (Eq, Show)

-- A valid reply has the assistant role. Tool calls cannot enter a reply.
data ChatChunk = ChatChunk
  { chatContent :: Text
  , chatThinking :: Maybe Text
  , chatDone :: Bool
  , chatDoneReason :: Maybe Text
  , chatResponseLogprobs :: [Logprob]
  , chatResponseMetadata :: Maybe ResponseMetadata
  }
  deriving (Eq, Show)

-- Decode one complete record. Keep the Value parser private so duplicate
-- keys and numeric limits are always checked against the original bytes.
decodeChatResponse :: Bool -> Bool -> ByteString -> Either String ChatResponse
decodeChatResponse includeLogprobs includeMetrics input = do
  (value, projection) <- decodeChecked (includeLogprobs || includeMetrics) input
  parseEither (parseResponse projection) value
  where
    parseResponse projection = withObject "Ollama chat response" $ \fields ->
      if KeyMap.member "error" fields
        then if any (\key -> KeyMap.member key fields) ["message", "done", "done_reason"]
          then fail "Ollama error object contains chat fields"
          else ChatProviderError <$> fields .: "error"
        else do
          (content, thinking) <- fields .: "message" >>= parseMessage
          done <- fields .: "done"
          reason <- fields .:! "done_reason"
          let numericFields = fromMaybe fields projection
              records = if includeLogprobs then parseLogprobs numericFields else []
              metadata = if includeMetrics && done then Just (parseMetadata numericFields) else Nothing
          pure (ChatReply (ChatChunk content thinking done reason records metadata))

parseMessage :: Value -> Parser (Text, Maybe Text)
parseMessage = withObject "Ollama chat message" $ \fields -> do
  role <- fields .: "role"
  tools <- fields .:! "tool_calls" :: Parser (Maybe [Value])
  if not (maybe True null tools)
    then fail "Unexpected Ollama tool calls"
    else if role == ("assistant" :: Text)
      then (,) <$> fields .: "content" <*> fields .:! "thinking"
      else fail "Expected Ollama assistant message"

data ChatIncomplete = ChatIncomplete
  deriving (Eq, Show)

-- A terminal record completes a stream immediately, including at EOF.
validateChatCompletion :: Maybe ChatChunk -> Either ChatIncomplete ()
validateChatCompletion (Just chunk) | chatDone chunk = Right ()
validateChatCompletion _ = Left ChatIncomplete

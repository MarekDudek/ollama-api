{-# LANGUAGE NoImplicitPrelude #-}
{-# LANGUAGE OverloadedStrings #-}

module Ollama.Generate
  ( GenerateRequest (..)
  , mkGenerateRequest
  , encodeGenerateRequest
  , generateEndpoint
  , generateMethod
  , generatePath
  , generateContentType
  , generateSuccessStatus
  , GenerateResponse (..)
  , GenerateChunk (..)
  , DetailedChunk (..)
  , decodeGenerateResponse
  , decodeDetailedResponse
  , GenerateIncomplete (..)
  , validateGenerateCompletion
  ) where

import Prelude
  ( Bool (False, True), Either (Left, Right), Eq, Int, Maybe (Nothing, Just), Show, String
  , any, either, fail, fmap, maybe, mempty, null, pure, ($), (.), (==), (&&), (||), (<>), (<$>)
  )
import Data.Aeson (Object, Value, withObject, (.:), (.:!))
import qualified Data.Aeson.Encoding as Encoding (encodingToLazyByteString, pairs)
import qualified Data.Aeson.KeyMap as KeyMap (member)
import Data.Aeson.Types (Parser, parseEither)
import Data.ByteString (ByteString)
import qualified Data.ByteString.Lazy as LBS (ByteString)
import Data.Maybe (fromMaybe)
import Data.Text (Text)
import Ollama.GenerationFields
  ( KeepAlive, Logprob, Logprobs, RequestFormat, ResponseMetadata, field, formatField, keepAliveField
  , optional, optionsField, parseLogprobs, parseMetadata, probabilityFields
  )
import Ollama.Internal.CheckedJSON (decodeChecked)
import Ollama.Internal.JSONEndpoint
  (JSONEndpoint, endpointMethod, endpointPath, endpointContentType, endpointSuccessStatus, postJSON)
import Ollama.JSON (CheckedObject)
import Ollama.Model (Model, modelText)

generateEndpoint :: JSONEndpoint
generateEndpoint = postJSON "/api/generate"

generateMethod, generatePath, generateContentType :: ByteString
generateMethod = endpointMethod generateEndpoint
generatePath = endpointPath generateEndpoint
generateContentType = endpointContentType generateEndpoint

generateSuccessStatus :: Int
generateSuccessStatus = endpointSuccessStatus generateEndpoint

data GenerateRequest = GenerateRequest
  { requestModel :: Model
  , requestPrompt :: Text
  , requestSystem :: Text
  , requestStream :: Bool
  , requestThink :: Maybe Bool
  , requestSuffix :: Maybe Text
  , requestImages :: [Text]
  , requestFormat :: Maybe RequestFormat
  , requestRaw :: Maybe Bool
  , requestKeepAlive :: Maybe KeepAlive
  , requestOptions :: Maybe CheckedObject
  , requestLogprobs :: Maybe Logprobs
  }

mkGenerateRequest :: Model -> Text -> Text -> Bool -> GenerateRequest
mkGenerateRequest model prompt system streaming = GenerateRequest
  { requestModel = model
  , requestPrompt = prompt
  , requestSystem = system
  , requestStream = streaming
  , requestThink = Nothing
  , requestSuffix = Nothing
  , requestImages = []
  , requestFormat = Nothing
  , requestRaw = Nothing
  , requestKeepAlive = Nothing
  , requestOptions = Nothing
  , requestLogprobs = Nothing
  }

-- Compose validated object encodings directly: decoding them to Value would
-- lose original numeric lexemes, including exponents outside Scientific.
encodeGenerateRequest :: GenerateRequest -> LBS.ByteString
encodeGenerateRequest request = Encoding.encodingToLazyByteString $ Encoding.pairs $
  field "model" (modelText (requestModel request))
  <> field "prompt" (requestPrompt request)
  <> (if requestRaw request == Just True then mempty else field "system" (requestSystem request))
  <> field "stream" (requestStream request)
  <> optional "think" (requestThink request)
  <> optional "raw" (requestRaw request)
  <> optional "suffix" (requestSuffix request)
  <> (if null (requestImages request) then mempty else field "images" (requestImages request))
  <> maybe mempty formatField (requestFormat request)
  <> maybe mempty keepAliveField (requestKeepAlive request)
  <> maybe mempty optionsField (requestOptions request)
  <> maybe mempty probabilityFields (requestLogprobs request)

data GenerateResponse
  = Generated GenerateChunk
  | ProviderError Text
  deriving (Eq, Show)

data GenerateChunk = GenerateChunk
  { responseText :: Text
  , responseThinking :: Maybe Text
  , responseDone :: Bool
  , responseDoneReason :: Maybe Text
  }
  deriving (Eq, Show)

data DetailedChunk = DetailedChunk
  { responseChunk :: GenerateChunk
  , responseLogprobs :: [Logprob]
  , responseMetadata :: Maybe ResponseMetadata
  }
  deriving (Eq, Show)

-- A Value has already lost duplicate-key information. Keep its schema
-- parser private so public byte decoding always checks the original keys.
parseResponse :: Bool -> Bool -> Maybe Object -> Value -> Parser (Either Text DetailedChunk)
parseResponse includeLogprobs includeMetrics projection = withObject "Ollama generate response" $ \fields ->
  if KeyMap.member "error" fields
    then
      if any (\key -> KeyMap.member key fields) ["response", "thinking", "done", "done_reason"]
        then fail "Ollama error object contains generation fields"
        else Left <$> fields .: "error"
    -- (.:!) parses present values as Text, so explicit null is rejected.
    else do
      body <- fields .: "response"
      thinking <- fields .:! "thinking"
      done <- fields .: "done"
      reason <- fields .:! "done_reason"
      let numericFields = fromMaybe fields projection
          records = if includeLogprobs then parseLogprobs numericFields else []
          metadata = if includeMetrics && done then Just (parseMetadata numericFields) else Nothing
      pure (Right (DetailedChunk (GenerateChunk body thinking done reason) records metadata))

-- Decode one complete JSON object. The outer Either reports JSON or schema errors.
decodeGenerateResponse :: ByteString -> Either String GenerateResponse
decodeGenerateResponse =
  fmap (either ProviderError (Generated . responseChunk)) . decodeDetailedResponse False False

decodeDetailedResponse :: Bool -> Bool -> ByteString -> Either String (Either Text DetailedChunk)
decodeDetailedResponse includeLogprobs includeMetrics input = do
  (value, projection) <- decodeChecked (includeLogprobs || includeMetrics) input
  parseEither (parseResponse includeLogprobs includeMetrics projection) value

data GenerateIncomplete = GenerateIncomplete
  deriving (Eq, Show)

-- At the end of input, an absent record or a progress record is incomplete.
-- A terminal record can also complete a stream before EOF.
validateGenerateCompletion :: Maybe GenerateChunk -> Either GenerateIncomplete ()
validateGenerateCompletion (Just chunk) | responseDone chunk = Right ()
validateGenerateCompletion _ = Left GenerateIncomplete

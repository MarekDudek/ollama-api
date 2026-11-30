{-# LANGUAGE NoImplicitPrelude #-}
{-# LANGUAGE OverloadedStrings #-}

module Ollama.Models
  ( modelsEndpoint, runningEndpoint, showEndpoint
  , ModelDetails (..)
  , AvailableModel (..)
  , RunningModel (..)
  , ModelDescription (..)
  , encodeShow
  , decodeModels
  , decodeRunning
  , decodeShow
  , showFields
  ) where

import Prelude
  ( Bool (True, False), Eq, Maybe, Show, all, fail, pure, traverse, ($), (++), (<$>), (<*>), (=<<)
  )

import Data.Aeson (FromJSON (parseJSON), Key, Object, Value (Bool, String), encode, object, withObject, (.:), (.:?), (.=))
import qualified Data.ByteString.Lazy as LBS (ByteString)
import Data.Int (Int64)
import Data.Text (Text)
import Ollama.Reply (FixedFields (..), ReplyDecoder, WireTime, decodeReply, nonnegative, optional, parseWireTime)
import Ollama.Model (Model, modelText)
import Ollama.Internal.JSONEndpoint (JSONEndpoint, getJSON, postJSON)

modelsEndpoint, runningEndpoint, showEndpoint :: JSONEndpoint
modelsEndpoint = getJSON "/api/tags"
runningEndpoint = getJSON "/api/ps"
showEndpoint = postJSON "/api/show"

data ModelDetails = ModelDetails
  { parentModel :: Maybe Text
  , modelFormat :: Maybe Text
  , modelFamily :: Maybe Text
  , modelFamilies :: Maybe [Text]
  , parameterSize :: Maybe Text
  , quantizationLevel :: Maybe Text
  }
  deriving (Eq, Show)

instance FromJSON ModelDetails where
  parseJSON = withObject "model details" $ \fields -> ModelDetails
    <$> optional fields "parent_model" <*> optional fields "format"
    <*> optional fields "family" <*> fields .:? "families"
    <*> optional fields "parameter_size" <*> optional fields "quantization_level"

data AvailableModel = AvailableModel
  { availableName :: Maybe Text
  , availableModel :: Maybe Text
  , availableSize :: Maybe Int64
  , availableDigest :: Maybe Text
  , availableModified :: Maybe Text
  , availableDetails :: Maybe ModelDetails
  , availableRemoteModel :: Maybe Text
  , availableRemoteHost :: Maybe Text
  }
  deriving (Eq, Show)

instance FromJSON AvailableModel where
  parseJSON = withObject "available model" $ \fields -> AvailableModel
    <$> optional fields "name" <*> optional fields "model"
    <*> (traverse nonnegative =<< optional fields "size")
    <*> optional fields "digest" <*> optional fields "modified_at"
    <*> optional fields "details" <*> optional fields "remote_model" <*> optional fields "remote_host"

data RunningModel = RunningModel
  { runningName :: Maybe Text
  , runningModel :: Maybe Text
  , runningSize :: Maybe Int64
  , runningDigest :: Maybe Text
  , runningDetails :: Maybe ModelDetails
  , runningExpiry :: Maybe WireTime
  , runningVRAM :: Maybe Int64
  , runningContext :: Maybe Int64
  }
  deriving (Eq, Show)

instance FromJSON RunningModel where
  parseJSON = withObject "running model" $ \fields -> RunningModel
    <$> optional fields "name" <*> optional fields "model"
    <*> (traverse nonnegative =<< optional fields "size")
    <*> optional fields "digest" <*> optional fields "details"
    <*> (traverse parseWireTime =<< optional fields "expires_at")
    <*> (traverse nonnegative =<< optional fields "size_vram")
    <*> (traverse nonnegative =<< optional fields "context_length")

data ModelDescription = ModelDescription
  { modelParameters :: Maybe Text
  , modelLicense :: Maybe Text
  , modelModified :: Maybe Text
  , describedDetails :: Maybe Object
  , modelTemplate :: Maybe Text
  , modelCapabilities :: Maybe [Text]
  , modelInfo :: Maybe Object
  , modelTensors :: Maybe [Object]
  , modelThinking :: Maybe Object
  , modelRenderer :: Maybe Text
  , modelParser :: Maybe Text
  , modelTemplateSource :: Maybe Text
  }
  deriving (Eq, Show)

decodeModels :: ReplyDecoder [AvailableModel]
decodeModels = decodeReply (inventoryFields ["modified_at", "remote_model", "remote_host"]) (.: "models")

decodeRunning :: ReplyDecoder [RunningModel]
decodeRunning = decodeReply (inventoryFields ["expires_at", "size_vram", "context_length"]) (.: "models")

inventoryFields :: [Key] -> FixedFields
inventoryFields extra = FixedFields [] [("models", FixedFields
  (["name", "model", "size", "digest"] ++ extra) [("details", detailFields)])]

detailFields :: FixedFields
detailFields = FixedFields ["parent_model", "format", "family", "families", "parameter_size", "quantization_level"] []

encodeShow :: Model -> Bool -> LBS.ByteString
encodeShow model verbose = encode (object ["model" .= modelText model, "verbose" .= verbose])

decodeShow :: ReplyDecoder ModelDescription
decodeShow = decodeReply showFields $ \fields -> ModelDescription
  <$> optional fields "parameters" <*> optional fields "license"
  <*> optional fields "modified_at" <*> optional fields "details"
  <*> optional fields "template" <*> optional fields "capabilities"
  <*> optional fields "model_info" <*> optional fields "tensors"
  <*> (traverse thinking =<< optional fields "thinking")
  <*> optional fields "renderer" <*> optional fields "parser" <*> optional fields "template_source"
  where
    thinking fields = do
      values <- fields .: "values"
      value <- fields .: "default"
      if all isSetting (value : values) then pure fields else fail "invalid thinking setting"
    isSetting (Bool _) = True
    isSetting (String _) = True
    isSetting _ = False

showFields :: FixedFields
showFields = FixedFields
  ["parameters", "license", "modified_at", "template", "capabilities", "model_info", "renderer", "parser", "template_source"]
  [ ("details", detailFields)
  , ("tensors", FixedFields ["name", "type", "shape"] [])
  , ("thinking", FixedFields ["values", "default"] [])
  ]

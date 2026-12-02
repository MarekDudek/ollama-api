{-# LANGUAGE NoImplicitPrelude #-}
{-# LANGUAGE OverloadedStrings #-}

module Ollama.Internal.NativeModels
  ( ShowInput (..), ShowSelection (..), defaultShowInput
  , ShowResult (..), ShowDescription (..), ShowDetails (..), ShowManifest (..)
  , ShowManifestsResult (..), ShowManifestDescription (..)
  , encodeShowInput, decodeShowResult
  , DiscoveryField (..), TagDiscovery (..)
  , ShowDiscoveryResult (..), ShowDiscoveryDescription (..), ShowDiscoveryManifest (..)
  , DiscoveryThinking (..), ThinkingMode (..)
  , decodeTagsDiscovery, decodeShowDiscovery
  , NativeTag (..), NativeRunningModel (..), decodeNativeTags, decodeNativePS
  ) where

import Data.Aeson (FromJSON (parseJSON), Key, Object, Value (Bool, Null, String), withObject, (.:), (.:?))
import qualified Data.Aeson.Encoding as Encoding (encodingToLazyByteString, pair, pairs)
import qualified Data.Aeson.KeyMap as KeyMap (lookup)
import Data.Aeson.Types (Parser, parseMaybe)
import qualified Data.ByteString.Lazy as LBS (ByteString)
import Data.Char (isSpace)
import Data.Int (Int64)
import Data.Text (Text)
import qualified Data.Text as Text (breakOnEnd, dropAround, isInfixOf, isSuffixOf, null, toLower)
import Data.Word (Word64)
import Ollama.GenerationFields (field, optional)
import Ollama.JSON (CheckedObject, objectEncoding)
import Ollama.Model (Model, modelText)
import Ollama.Models (AvailableModel, ModelDetails (..), RunningModel)
import Ollama.Reply (FixedFields (..), ReplyDecoder, decodeReply, nonnegative)
import qualified Ollama.Reply as Reply (optional)
import Prelude
  ( Bool (True), Eq, Maybe (Just, Nothing), Show, elem, fail, foldMap, mempty, not, otherwise, pure, traverse
  , ($), (&&), (.), (<>), (<$>), (<*>), (=<<), (==), (||)
  )

data ShowInput = ShowInput
  { showModel :: Model
  , showVerbose :: Bool
  , showSelection :: ShowSelection
  , showSystemOverride :: Maybe Text
  , showOptions :: Maybe CheckedObject
  }

-- The configured server rejects combining runner selection and all manifests.
data ShowSelection = DefaultManifest | SelectRunner Text | AllManifests
  deriving (Eq, Show)

defaultShowInput :: Model -> Bool -> ShowInput
defaultShowInput model verbose = ShowInput model verbose DefaultManifest Nothing Nothing

data ShowResult
  = ShowModel ShowDescription
  | ShowAllManifests ShowManifestsResult
  deriving (Eq, Show)

data ShowDescription = ShowDescription
  { showLicense :: Maybe Text
  , showModelfile :: Maybe Text
  , showParameters :: Maybe Text
  , showTemplate :: Maybe Text
  , showSystem :: Maybe Text
  , showRenderer :: Maybe Text
  , showParser :: Maybe Text
  , showTemplateSource :: Maybe Text
  , showDetails :: Maybe ShowDetails
  , showMessages :: Maybe [Object]
  , showRemoteModel :: Maybe Text
  , showRemoteHost :: Maybe Text
  , showModelInfo :: Maybe Object
  , showProjectorInfo :: Maybe Object
  , showTensors :: Maybe [Object]
  , showCapabilities :: Maybe [Text]
  , showThinking :: Maybe Object
  , showVoices :: Maybe [Text]
  , showManifests :: Maybe [ShowManifest]
  , showModifiedAt :: Maybe Text
  , showRequires :: Maybe Text
  }
  deriving (Eq, Show)

data ShowDetails = ShowDetails
  { showModelDetails :: ModelDetails
  , showContextLength :: Maybe Int64
  , showEmbeddingLength :: Maybe Int64
  , showDetailsRunner :: Maybe Text
  }
  deriving (Eq, Show)

data ShowManifest = ShowManifest
  { showManifestDigest :: Maybe Text
  , showManifestRunner :: Maybe Text
  , showManifestFormat :: Maybe Text
  , showManifestSelected :: Maybe Bool
  }
  deriving (Eq, Show)

data ShowManifestsResult = ShowManifestsResult
  { showManifestsLicense :: Maybe Text
  , showManifestDescriptions :: [ShowManifestDescription]
  }
  deriving (Eq, Show)

data ShowManifestDescription = ShowManifestDescription
  { showChildRunner :: Maybe Text
  , showChildDescription :: ShowDescription
  }
  deriving (Eq, Show)

encodeShowInput :: ShowInput -> LBS.ByteString
encodeShowInput input = Encoding.encodingToLazyByteString $ Encoding.pairs $
  field "model" (modelText (showModel input)) <> field "verbose" (showVerbose input)
    <> selection <> optional "system" (showSystemOverride input)
    <> foldMap (Encoding.pair "options" . objectEncoding) (showOptions input)
  where
    selection = case showSelection input of
      DefaultManifest -> mempty
      SelectRunner runner -> field "runner" runner
      AllManifests -> field "all_manifests" True

decodeShowResult :: ShowInput -> ReplyDecoder ShowResult
decodeShowResult input
  | expectsManifestList input = decodeReply allManifestFields parseAllManifests
  | otherwise = decodeReply (showDescriptionFields []) (\o -> ShowModel <$> parseShowDescription o)

expectsManifestList :: ShowInput -> Bool
expectsManifestList input = showSelection input == AllManifests && not (hasCloudSource (showModel input))

-- The pinned handler clears all_manifests when proxying explicit cloud references.
-- The server still validates the full reference and receives its original spelling.
hasCloudSource :: Model -> Bool
hasCloudSource model = not (Text.null prefix) &&
  (suffix == "cloud" || ("-cloud" `Text.isSuffixOf` suffix && not ("/" `Text.isInfixOf` suffix)))
  where
    (prefix, rawSuffix) = Text.breakOnEnd ":" (modelText model)
    suffix = Text.toLower (Text.dropAround isGoSpace rawSuffix)
    -- Go's strings.TrimSpace includes these Unicode White_Space characters.
    isGoSpace c = isSpace c || c `elem` ['\x0085', '\x2028', '\x2029']

parseAllManifests :: Object -> Parser ShowResult
parseAllManifests o = do
  license <- Reply.optional o "license"
  descriptions <- traverse parseChild =<< o .: "manifests"
  pure (ShowAllManifests (ShowManifestsResult license descriptions))
  where
    parseChild = withObject "manifest description" $ \child -> ShowManifestDescription
      <$> Reply.optional child "runner" <*> parseShowDescription child

allManifestFields :: FixedFields
allManifestFields = FixedFields ["license"] [("manifests", showDescriptionFields ["runner"])]

parseShowDescription :: Object -> Parser ShowDescription
parseShowDescription o = ShowDescription
  <$> Reply.optional o "license" <*> Reply.optional o "modelfile" <*> Reply.optional o "parameters"
  <*> Reply.optional o "template" <*> Reply.optional o "system" <*> Reply.optional o "renderer"
  <*> Reply.optional o "parser" <*> Reply.optional o "template_source"
  <*> (traverse parseDetails =<< Reply.optional o "details")
  <*> Reply.optional o "messages" <*> Reply.optional o "remote_model" <*> Reply.optional o "remote_host"
  <*> o .:? "model_info"
  <*> Reply.optional o "projector_info" <*> Reply.optional o "tensors" <*> Reply.optional o "capabilities"
  <*> Reply.optional o "thinking" <*> Reply.optional o "voices"
  <*> (traverse (traverse parseManifest) =<< Reply.optional o "manifests")
  <*> Reply.optional o "modified_at" <*> Reply.optional o "requires"

showDescriptionFields :: [Key] -> FixedFields
showDescriptionFields extraFields = FixedFields
  (extraFields <>
    [ "license", "modelfile", "parameters", "template", "system", "renderer", "parser"
    , "template_source", "remote_model", "remote_host", "model_info", "projector_info"
    , "capabilities", "voices", "modified_at", "requires"
    ])
  [ ("details", fullDetailFields)
  , ("messages", FixedFields ["role", "content"] [])
  , ("tensors", FixedFields ["name", "type", "shape"] [])
  , ("thinking", FixedFields ["values", "default"] [])
  , ("manifests", FixedFields ["digest", "runner", "format", "selected"] [])
  ]

parseDetails :: Value -> Parser ShowDetails
parseDetails value = withObject "model details" parse value
  where
    parse o = ShowDetails <$> parseJSON value
      <*> (traverse nonnegative =<< Reply.optional o "context_length")
      <*> (traverse nonnegative =<< Reply.optional o "embedding_length")
      <*> Reply.optional o "runner"

parseManifest :: Value -> Parser ShowManifest
parseManifest = withObject "manifest summary" $ \o -> ShowManifest
  <$> Reply.optional o "digest" <*> Reply.optional o "runner"
  <*> Reply.optional o "format" <*> Reply.optional o "selected"

-- | Inventory data with the manifest details and advertised capabilities.
data NativeTag = NativeTag
  { nativeTagModel :: AvailableModel
  , nativeTagDetails :: Maybe ShowDetails
  , nativeTagCapabilities :: Maybe [Text]
  }
  deriving (Eq, Show)

-- | Runtime data with the runner that serves the model.
data NativeRunningModel = NativeRunningModel
  { nativeRunningModel :: RunningModel
  , nativeRunningRunner :: Maybe Text
  , nativeRunningDetails :: Maybe ShowDetails
  }
  deriving (Eq, Show)

decodeNativeTags :: ReplyDecoder [NativeTag]
decodeNativeTags = decodeReply (modelInventoryFields ["modified_at", "remote_model", "remote_host", "capabilities"])
  (\o -> traverse parseTag =<< o .: "models")
  where
    parseTag value = withObject "inventory entry" (\o ->
      NativeTag <$> parseJSON value <*> (traverse parseDetails =<< o .:? "details")
        <*> o .:? "capabilities") value

decodeNativePS :: ReplyDecoder [NativeRunningModel]
decodeNativePS = decodeReply (modelInventoryFields ["expires_at", "size_vram", "context_length", "runner"])
  (\o -> traverse parseRunning =<< o .: "models")
  where
    parseRunning value = withObject "running model" (\o ->
      NativeRunningModel <$> parseJSON value <*> o .:? "runner"
        <*> (traverse parseDetails =<< o .:? "details")) value

modelInventoryFields :: [Key] -> FixedFields
modelInventoryFields extra = FixedFields [] [("models", FixedFields
  (["name", "model", "size", "digest"] <> extra) [("details", fullDetailFields)])]

fullDetailFields :: FixedFields
fullDetailFields = FixedFields
  ["parent_model", "format", "family", "families", "parameter_size", "quantization_level",
   "context_length", "embedding_length", "runner"] []

-- | State of an optional provider field whose validity matters independently.
data DiscoveryField a
  = DiscoveryUnknown
    -- ^ The member is absent or JSON null.
  | DiscoveryMalformed
    -- ^ The non-null value failed the field's type check.
  | DiscoveryPresent a
    -- ^ The provider supplied a value of the expected type.
  deriving (Eq, Show)

-- | An inventory entry. Ordinary metadata is absent when missing, null or
-- malformed. Names and other text retain their provider spelling.
data TagDiscovery = TagDiscovery
  { tagDiscoveryName :: Maybe Text
  , tagDiscoveryModel :: Maybe Text
  , tagDiscoverySize :: Maybe Word64
  , tagDiscoveryDigest :: Maybe Text
  , tagDiscoveryModifiedAt :: Maybe Text
  , tagDiscoveryDetails :: Maybe ModelDetails
  , tagDiscoveryRemoteModel :: DiscoveryField Text
  , tagDiscoveryRemoteHost :: DiscoveryField Text
  }
  deriving (Eq, Show)

-- | The Show projection follows the request's effective manifest selection.
data ShowDiscoveryResult
  = ShowDiscoveryModel ShowDiscoveryDescription
  | ShowDiscoveryAllManifests [ShowDiscoveryManifest]
  deriving (Eq, Show)

-- | The selected model's catalogue facts. Capabilities are present only when
-- the complete array consists of strings. Remote markers report wire types
-- and leave backing classification to the caller.
data ShowDiscoveryDescription = ShowDiscoveryDescription
  { showDiscoveryDetails :: Maybe ModelDetails
  , showDiscoveryRemoteModel :: DiscoveryField Text
  , showDiscoveryRemoteHost :: DiscoveryField Text
  , showDiscoveryCapabilities :: DiscoveryField [Text]
  , showDiscoveryThinking :: DiscoveryField DiscoveryThinking
  }
  deriving (Eq, Show)

-- | One entry in a local all-manifests response, in provider order.
data ShowDiscoveryManifest = ShowDiscoveryManifest
  { showDiscoveryRunner :: Maybe Text
  , showDiscoveryDescription :: ShowDiscoveryDescription
  }
  deriving (Eq, Show)

-- | The advertised thinking modes and default are checked independently.
data DiscoveryThinking = DiscoveryThinking
  { discoveryThinkingValues :: DiscoveryField [ThinkingMode]
  , discoveryThinkingDefault :: DiscoveryField ThinkingMode
  }
  deriving (Eq, Show)

-- | An advertised boolean toggle or a provider-defined named level.
data ThinkingMode = ThinkingToggle Bool | ThinkingLevel Text
  deriving (Eq, Show)

decodeTagsDiscovery :: ReplyDecoder [TagDiscovery]
decodeTagsDiscovery = decodeReply fields $ \o -> traverse parseTag =<< o .: "models"
  where
    fields = FixedFields [] [("models", FixedFields
      ["name", "model", "size", "digest", "modified_at", "remote_model", "remote_host"]
      [("details", discoveryDetailFields)])]
    parseTag = withObject "inventory entry" $ \o -> pure TagDiscovery
      { tagDiscoveryName = discoveryMetadata parseJSON o "name"
      , tagDiscoveryModel = discoveryMetadata parseJSON o "model"
      , tagDiscoverySize = discoveryMetadata parseJSON o "size"
      , tagDiscoveryDigest = discoveryMetadata parseJSON o "digest"
      , tagDiscoveryModifiedAt = discoveryMetadata parseJSON o "modified_at"
      , tagDiscoveryDetails = discoveryMetadata parseDiscoveryDetails o "details"
      , tagDiscoveryRemoteModel = discoveryField parseJSON o "remote_model"
      , tagDiscoveryRemoteHost = discoveryField parseJSON o "remote_host"
      }

decodeShowDiscovery :: ShowInput -> ReplyDecoder ShowDiscoveryResult
decodeShowDiscovery input
  | expectsManifestList input = decodeReply (FixedFields [] [("manifests", fields ["runner"])]) $
      \o -> ShowDiscoveryAllManifests <$> (traverse parseChild =<< o .: "manifests")
  | otherwise = decodeReply (fields []) (pure . ShowDiscoveryModel . describe)
  where
    fields extra = FixedFields (extra <> ["remote_model", "remote_host", "capabilities"])
      [("details", discoveryDetailFields), ("thinking", FixedFields ["values", "default"] [])]
    parseChild = withObject "manifest description" $ \o ->
      pure (ShowDiscoveryManifest (discoveryMetadata parseJSON o "runner") (describe o))
    describe o = ShowDiscoveryDescription
      { showDiscoveryDetails = discoveryMetadata parseDiscoveryDetails o "details"
      , showDiscoveryRemoteModel = discoveryField parseJSON o "remote_model"
      , showDiscoveryRemoteHost = discoveryField parseJSON o "remote_host"
      , showDiscoveryCapabilities = discoveryField parseJSON o "capabilities"
      , showDiscoveryThinking = discoveryField parseDiscoveryThinking o "thinking"
      }

discoveryDetailFields :: FixedFields
discoveryDetailFields =
  FixedFields ["parent_model", "format", "family", "families", "parameter_size", "quantization_level"] []

parseDiscoveryDetails :: Value -> Parser ModelDetails
parseDiscoveryDetails = withObject "model details" $ \o -> pure ModelDetails
  { parentModel = discoveryMetadata parseJSON o "parent_model"
  , modelFormat = discoveryMetadata parseJSON o "format"
  , modelFamily = discoveryMetadata parseJSON o "family"
  , modelFamilies = discoveryMetadata parseJSON o "families"
  , parameterSize = discoveryMetadata parseJSON o "parameter_size"
  , quantizationLevel = discoveryMetadata parseJSON o "quantization_level"
  }

parseDiscoveryThinking :: Value -> Parser DiscoveryThinking
parseDiscoveryThinking = withObject "thinking" $ \o -> pure DiscoveryThinking
  { discoveryThinkingValues = discoveryField parseJSON o "values"
  , discoveryThinkingDefault = discoveryField parseJSON o "default"
  }

instance FromJSON ThinkingMode where
  parseJSON (Bool value) = pure (ThinkingToggle value)
  parseJSON (String value) = pure (ThinkingLevel value)
  parseJSON _ = fail "expected a boolean or named thinking level"

discoveryMetadata :: (Value -> Parser a) -> Object -> Key -> Maybe a
discoveryMetadata parse o key = case discoveryField parse o key of
  DiscoveryPresent value -> Just value
  _ -> Nothing

discoveryField :: (Value -> Parser a) -> Object -> Key -> DiscoveryField a
discoveryField parse o key = case KeyMap.lookup key o of
  Nothing -> DiscoveryUnknown
  Just Null -> DiscoveryUnknown
  Just value -> case parseMaybe parse value of
    Just valid -> DiscoveryPresent valid
    Nothing -> DiscoveryMalformed

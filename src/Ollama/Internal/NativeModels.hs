{-# LANGUAGE NoImplicitPrelude #-}
{-# LANGUAGE OverloadedStrings #-}

module Ollama.Internal.NativeModels
  ( ShowInput (..), ShowSelection (..), defaultShowInput
  , ShowResult (..), ShowDescription (..), ShowDetails (..), ShowManifest (..)
  , ShowManifestsResult (..), ShowManifestDescription (..)
  , encodeShowInput, decodeShowResult
  ) where

import Data.Aeson (Key, Object, Value, withObject, (.:), (.:?))
import qualified Data.Aeson.Encoding as Encoding (encodingToLazyByteString, pair, pairs)
import Data.Aeson.Types (Parser, parseJSON)
import qualified Data.ByteString.Lazy as LBS (ByteString)
import Data.Char (isSpace)
import Data.Int (Int64)
import Data.Text (Text)
import qualified Data.Text as Text (breakOnEnd, dropAround, isInfixOf, isSuffixOf, null, toLower)
import Ollama.GenerationFields (field, optional)
import Ollama.JSON (CheckedObject, objectEncoding)
import Ollama.Model (Model, modelText)
import Ollama.Models (ModelDetails)
import Ollama.Reply (FixedFields (..), ReplyDecoder, decodeReply, nonnegative)
import qualified Ollama.Reply as Reply (optional)
import Prelude
  ( Bool (True), Eq, Maybe (Nothing), Show, elem, foldMap, mempty, not, pure, traverse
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
decodeShowResult input = case showSelection input of
  AllManifests | not (hasCloudSource (showModel input)) -> decodeReply allManifestFields parseAllManifests
  _ -> decodeReply (showDescriptionFields []) (\o -> ShowModel <$> parseShowDescription o)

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
  [ ("details", FixedFields
      ["parent_model", "format", "family", "families", "parameter_size", "quantization_level",
       "context_length", "embedding_length", "runner"] [])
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

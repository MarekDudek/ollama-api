{-# LANGUAGE NoImplicitPrelude #-}
{-# LANGUAGE OverloadedStrings #-}

module Ollama.Embed
  ( embedEndpoint
  , legacyEmbeddingsEndpoint
  , EmbedInput (..)
  , EmbedRequest
  , mkEmbedRequest
  , EmbedResponse (..)
  , encodeEmbed
  , decodeEmbed
  ) where

import Prelude
  ( Bool (False), Either (Left, Right), Eq, Int, Maybe, Show, String, all, fail, foldMap, length
  , maybe, mempty, not, null, otherwise, pure, traverse
  , ($), (.), (&&), (==), (<=), (<>), (<$>), (<*>), (=<<)
  )

import Control.Monad (unless)
import qualified Data.Aeson.Encoding as Encoding (encodingToLazyByteString, pairs)
import Data.Aeson ((.:))
import qualified Data.ByteString.Lazy as LBS (ByteString)
import Data.Int (Int64)
import Data.List.NonEmpty (NonEmpty)
import qualified Data.List.NonEmpty as NonEmpty (length, toList)
import Data.Scientific (Scientific)
import Data.Text (Text)
import Ollama.JSON (CheckedObject)
import Ollama.GenerationFields (KeepAlive, field, keepAliveField, optionsField)
import Ollama.Model (Model, modelText)
import Ollama.Reply (FixedFields (..), ReplyDecoder, decodeReply, nonnegative, optional)
import Ollama.Internal.JSONEndpoint (JSONEndpoint, postJSON)

embedEndpoint :: JSONEndpoint
embedEndpoint = postJSON "/api/embed"

legacyEmbeddingsEndpoint :: JSONEndpoint
legacyEmbeddingsEndpoint = postJSON "/api/embeddings"

data EmbedInput = SingleInput Text | BatchInput (NonEmpty Text)
  deriving (Eq, Show)

data EmbedRequest = EmbedRequest
  { embedModel :: Model
  , embedInput :: EmbedInput
  , embedTruncate :: Bool
  , embedDimensions :: Maybe Int64
  , embedKeepAlive :: Maybe KeepAlive
  , embedOptions :: Maybe CheckedObject
  }

mkEmbedRequest :: Model -> EmbedInput -> Bool -> Maybe Int64 -> Maybe KeepAlive -> Maybe CheckedObject
  -> Either String EmbedRequest
mkEmbedRequest model input truncateInput dimensions residency options
  | maybe False (<= 0) dimensions = Left "embedding dimensions must be positive"
  | otherwise = Right (EmbedRequest model input truncateInput dimensions residency options)

data EmbedResponse = EmbedResponse
  { embeddingModel :: Maybe Text
  , vectors :: [[Scientific]]
  , vectorWidth :: Int
  , embeddingTotal :: Maybe Int64
  , embeddingLoad :: Maybe Int64
  , embeddingInputTokens :: Maybe Int64
  }
  deriving (Eq, Show)

encodeEmbed :: EmbedRequest -> LBS.ByteString
encodeEmbed request = Encoding.encodingToLazyByteString . Encoding.pairs $
  field "model" (modelText (embedModel request))
    <> inputField (embedInput request)
    <> field "truncate" (embedTruncate request)
    <> maybe mempty (field "dimensions") (embedDimensions request)
    <> foldMap keepAliveField (embedKeepAlive request)
    <> foldMap optionsField (embedOptions request)
  where
    inputField (SingleInput input) = field "input" input
    inputField (BatchInput inputs) = field "input" (NonEmpty.toList inputs)

decodeEmbed :: EmbedInput -> ReplyDecoder EmbedResponse
decodeEmbed input = decodeReply embedFields $ \fields -> do
  embeddings <- fields .: "embeddings"
  width <- case embeddings of
    vector : _ | not (null vector) -> pure (length vector)
    _ -> fail "expected nonempty embeddings"
  unless (length embeddings == inputCount && all ((== width) . length) embeddings) $
    fail "inconsistent embedding response shape"
  EmbedResponse <$> optional fields "model" <*> pure embeddings <*> pure width
    <*> (traverse nonnegative =<< optional fields "total_duration")
    <*> (traverse nonnegative =<< optional fields "load_duration")
    <*> (traverse nonnegative =<< optional fields "prompt_eval_count")
  where
    embedFields = FixedFields ["embeddings", "model", "total_duration", "load_duration", "prompt_eval_count"] []
    inputCount = case input of
      SingleInput _ -> 1
      BatchInput inputs -> NonEmpty.length inputs

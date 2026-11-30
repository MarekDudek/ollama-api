{-# LANGUAGE NoImplicitPrelude #-}
{-# LANGUAGE OverloadedStrings #-}

module Ollama.GenerationFields
  ( RequestFormat (JSONFormat, SchemaFormat)
  , KeepAlive (UnloadImmediately, KeepIndefinitely, KeepAliveString)
  , Logprobs (Logprobs, topAlternatives)
  , TokenProbability (TokenProbability, tokenText, tokenLogprob, tokenBytes)
  , Logprob (Logprob, generatedToken, alternativeTokens)
  , ResponseMetadata (ResponseMetadata, responseModel, responseCreatedAt, totalDuration, loadDuration,
      promptEvalCount, promptEvalCachedCount, promptEvalDuration, evalCount, evalDuration)
  , field
  , optional
  , formatField
  , keepAliveField
  , optionsField
  , probabilityFields
  , parseLogprobs
  , parseMetadata
  ) where

import Prelude
  ( Bool (True), Double, Eq, Int, Maybe (Just, Nothing), Show, fail, isInfinite, maybe, mempty, not, pure
  , (&&), (.), ($), (<$>), (<*>), (<), (<=), (<>)
  )
import Data.Aeson (Key, Object, ToJSON (toEncoding), withObject, (.:))
import qualified Data.Aeson.Encoding as Encoding (Series, pair)
import Data.Aeson.Types (parseMaybe)
import Data.Int (Int64)
import Data.Maybe (fromMaybe, mapMaybe)
import Data.Scientific (Scientific, coefficient, toBoundedInteger, toRealFloat)
import Data.Text (Text)
import qualified Data.Text as Text (null)
import Data.Word (Word8)
import Numeric.Natural (Natural)
import Ollama.JSON (CheckedObject, objectEncoding, optionalValue)

data RequestFormat = JSONFormat | SchemaFormat CheckedObject

-- Strings are provider-interpreted, not locally validated durations.
data KeepAlive
  = UnloadImmediately
  | KeepIndefinitely
  | KeepAliveString Text
  deriving (Eq, Show)

data Logprobs = Logprobs
  { topAlternatives :: Maybe Natural
  }
  deriving (Eq, Show)

field :: ToJSON a => Key -> a -> Encoding.Series
field key = Encoding.pair key . toEncoding

optional :: ToJSON a => Key -> Maybe a -> Encoding.Series
optional key = maybe mempty (field key)

formatField :: RequestFormat -> Encoding.Series
formatField JSONFormat = field "format" ("json" :: Text)
formatField (SchemaFormat schema) = Encoding.pair "format" (objectEncoding schema)

keepAliveField :: KeepAlive -> Encoding.Series
keepAliveField UnloadImmediately = field "keep_alive" (0 :: Int)
keepAliveField KeepIndefinitely = field "keep_alive" (-1 :: Int)
keepAliveField (KeepAliveString value) = field "keep_alive" value

optionsField :: CheckedObject -> Encoding.Series
optionsField = Encoding.pair "options" . objectEncoding

probabilityFields :: Logprobs -> Encoding.Series
probabilityFields config = field "logprobs" True <> optional "top_logprobs" (topAlternatives config)

data TokenProbability = TokenProbability
  { tokenText :: Text
  , tokenLogprob :: Scientific
  , tokenBytes :: Maybe [Word8]
  }
  deriving (Eq, Show)

data Logprob = Logprob
  { generatedToken :: TokenProbability
  , alternativeTokens :: [TokenProbability]
  }
  deriving (Eq, Show)

parseLogprobs :: Object -> [Logprob]
parseLogprobs fields = mapMaybe (parseMaybe parseLogprob) (arrayField "logprobs" fields)
  where
    parseLogprob = withObject "token log probability" $ \record ->
      Logprob <$> token record
        <*> pure (mapMaybe (parseMaybe (withObject "alternative token" token))
          (arrayField "top_logprobs" record))
    token record = do
      text <- record .: "token"
      probability <- record .: "logprob"
      if coefficient probability <= 0 && not (isInfinite (toRealFloat probability :: Double))
        then pure (TokenProbability text probability (optionalValue "bytes" record))
        else fail "unusable log probability"
    arrayField name = fromMaybe [] . optionalValue name

data ResponseMetadata = ResponseMetadata
  { responseModel :: Maybe Text
  , responseCreatedAt :: Maybe Text
  , totalDuration :: Maybe Int64
  , loadDuration :: Maybe Int64
  , promptEvalCount :: Maybe Int64
  , promptEvalCachedCount :: Maybe Int64
  , promptEvalDuration :: Maybe Int64
  , evalCount :: Maybe Int64
  , evalDuration :: Maybe Int64
  }
  deriving (Eq, Show)

parseMetadata :: Object -> ResponseMetadata
parseMetadata fields = ResponseMetadata
  (text "model")
  (text "created_at")
  (nonnegative "total_duration")
  (nonnegative "load_duration")
  (nonnegative "prompt_eval_count")
  (nonnegative "prompt_eval_cached_count")
  (nonnegative "prompt_eval_duration")
  (nonnegative "eval_count")
  (nonnegative "eval_duration")
  where
    text key = do
      value <- optionalValue key fields
      if Text.null value then Nothing else Just value
    nonnegative key = do
      value <- optionalValue key fields
      if coefficient value < 0 then Nothing else toBoundedInteger value

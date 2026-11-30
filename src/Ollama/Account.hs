{-# LANGUAGE NoImplicitPrelude #-}
{-# LANGUAGE OverloadedStrings #-}

module Ollama.Account
  ( usageEndpoint, balanceEndpoint
  , UsageRange (..)
  , UsageScope (..)
  , UsageQuery (..)
  , rangeLabel
  , scopeLabel
  , encodeUsageQuery
  , Usage (..)
  , UsageMetrics (..)
  , UsageSummary (..)
  , UsageBucket (..)
  , Balance (..)
  , Included (..)
  , Period (..)
  , LegacyLimit (..)
  , decodeUsage
  , decodeBalance
  ) where

import Prelude
  ( Bool (True, False), Eq, Maybe (Just, Nothing), Show, any, fail, length, lookup, map, maybe, not, null, otherwise
  , pure, realToFrac, show, toInteger, traverse, ($), (&&), (||), (==), (/=), (<), (>), (<=), (<>), (++)
  , (+), (<$>), (<*>), (=<<), (>>=)
  )

import Control.Monad (unless, when)
import Data.Aeson (FromJSON (parseJSON), Object, Value, withObject, (.:))
import qualified Data.Aeson.KeyMap as KeyMap (member)
import Data.Aeson.Types (Parser)
import Data.ByteString (ByteString)
import Data.Fixed (mod')
import Data.Int (Int64)
import Data.Scientific (Scientific, base10Exponent, coefficient)
import Data.Text (Text)
import Data.Text.Encoding (encodeUtf8)
import Data.Time (NominalDiffTime, diffUTCTime, utctDayTime)
import Ollama.Reply (FixedFields (..), ReplyDecoder, WireTime, decodeReply, nonnegative, optional, utcTime)
import Ollama.Internal.JSONEndpoint (JSONEndpoint, getJSON)

usageEndpoint, balanceEndpoint :: JSONEndpoint
usageEndpoint = getJSON "/api/usage"
balanceEndpoint = getJSON "/api/balance"

data UsageRange = Hours24 | Days7 | Days30
  deriving (Eq, Show)

data UsageScope = Self | Team
  deriving (Eq, Show)

data UsageQuery = UsageQuery UsageRange UsageScope Bool
  deriving (Eq, Show)

rangeLabel :: UsageRange -> Text
rangeLabel Hours24 = "24h"
rangeLabel Days7 = "7d"
rangeLabel Days30 = "30d"

scopeLabel :: UsageScope -> Text
scopeLabel Self = "self"
scopeLabel Team = "team"

encodeUsageQuery :: UsageQuery -> ByteString
encodeUsageQuery (UsageQuery range scope grouped) =
  "?range=" <> encodeUtf8 (rangeLabel range) <> "&scope=" <> encodeUtf8 (scopeLabel scope)
    <> (if grouped then "&group_by=model" else "")

data Usage = Usage
  { usageRange :: UsageRange
  , usageScope :: UsageScope
  , usageGranularity :: Text
  , usageGroupBy :: Maybe Text
  , usageFrom :: WireTime
  , usageUntil :: WireTime
  , usageTotals :: UsageSummary
  , usageBuckets :: [UsageBucket]
  }
  deriving (Eq, Show)

data UsageMetrics = UsageMetrics
  { requestCount :: Int64
  , usageValue :: Maybe Scientific
  , inputTokens :: Maybe Int64
  , cachedTokens :: Maybe Int64
  , outputTokens :: Maybe Int64
  }
  deriving (Eq, Show)

instance FromJSON UsageMetrics where
  parseJSON = withObject "usage metrics" metrics

metrics :: Object -> Parser UsageMetrics
metrics fields = UsageMetrics
    <$> (nonnegative =<< fields .: "request_count")
    <*> optional fields "usage_usd" <*> optional fields "input_tokens"
    <*> optional fields "cached_input_tokens" <*> optional fields "output_tokens"

data UsageSummary = UsageSummary
  { summaryMetrics :: UsageMetrics
  , summaryGroups :: Maybe [(Text, UsageMetrics)]
  , summaryRemainder :: Maybe UsageMetrics
  }
  deriving (Eq, Show)

parseUsageSummary :: Bool -> Object -> Parser UsageSummary
parseUsageSummary grouped fields = do
  when (not grouped && (KeyMap.member "groups" fields || KeyMap.member "remainder" fields)) $
    fail "usage breakdown requires grouping"
  UsageSummary
    <$> metrics fields
    <*> (traverse (traverse group) =<< optional fields "groups")
    <*> optional fields "remainder"
  where
    group = withObject "usage group" $ \entry ->
      (,) <$> entry .: "model" <*> metrics entry

data UsageBucket = UsageBucket WireTime WireTime (Maybe Bool) UsageSummary
  deriving (Eq, Show)

parseUsageBucket :: Bool -> Value -> Parser UsageBucket
parseUsageBucket grouped = withObject "usage bucket" $ \fields -> do
  from <- fields .: "from"
  untilTime <- fields .: "until"
  checkInterval from untilTime
  UsageBucket from untilTime <$> optional fields "partial" <*> parseUsageSummary grouped fields

decodeUsage :: UsageQuery -> ReplyDecoder Usage
decodeUsage (UsageQuery requestedRange requestedScope requestedGrouping) = decodeReply usageFields $ \fields -> do
  range <- enum "range" (map (\item -> (rangeLabel item, item)) [Hours24, Days7, Days30])
    =<< fields .: "range"
  scope <- enum "scope" (map (\item -> (scopeLabel item, item)) [Self, Team])
    =<< fields .: "scope"
  unless (range == requestedRange && scope == requestedScope) $
    fail "usage range or scope does not match the request"
  granularity <- fields .: "granularity"
  unless (granularity == if range == Hours24 then "hour" else "day") $
    fail "invalid usage granularity"
  grouped <- optional fields "group_by"
  unless (grouped == if requestedGrouping then Just "model" else Nothing) $
    fail "usage grouping does not match the request"
  from <- fields .: "from"
  untilTime <- fields .: "until"
  checkInterval from untilTime
  totals <- parseUsageSummary requestedGrouping =<< fields .: "totals"
  buckets <- traverse (parseUsageBucket requestedGrouping) =<< fields .: "buckets"
  unless (length buckets == bucketCount range) $
    fail "invalid usage bucket count"
  checkCoverage (if range == Hours24 then 3600 else 86400) from untilTime buckets
  pure (Usage range scope granularity grouped from untilTime totals buckets)
  where
    enum label choices value = maybe (fail ("unexpected " ++ label)) pure (lookup value choices)
    bucketCount Hours24 = 25
    bucketCount Days7 = 8
    bucketCount Days30 = 31

usageFields :: FixedFields
usageFields = FixedFields ["range", "scope", "granularity", "group_by", "from", "until"]
  [("totals", summaryFields []), ("buckets", summaryFields ["from", "until", "partial"])]
  where
    metricsFields = ["request_count", "usage_usd", "input_tokens", "cached_input_tokens", "output_tokens"]
    summaryFields extra = FixedFields (extra ++ metricsFields)
      [("groups", FixedFields ("model" : metricsFields) []), ("remainder", FixedFields metricsFields [])]

checkCoverage :: NominalDiffTime -> WireTime -> WireTime -> [UsageBucket] -> Parser ()
checkCoverage width from untilTime = cover (utcTime from)
  where
    cover next [] = unless (next == utcTime untilTime) (fail "usage buckets do not reach the window end")
    cover next (UsageBucket start end partial _ : rest) = do
      let startTime = utcTime start
          endTime = utcTime end
          startSeconds = utctDayTime startTime
          duration = diffUTCTime endTime startTime
          final = null rest
      unless (startTime == next) (fail "usage buckets do not cover a continuous window")
      unless ((partial == Just True) == final) (fail "invalid usage partial marker")
      unless (startSeconds < 86400 && startSeconds `mod'` realToFrac width == 0
          && (if final then duration <= width else duration == width)) $
        fail "usage buckets do not match the UTC granularity"
      cover endTime rest

checkInterval :: WireTime -> WireTime -> Parser ()
checkInterval from untilTime = unless (utcTime from < utcTime untilTime) (fail "invalid time interval")

data Balance = Balance Included (Maybe Scientific)
  deriving (Eq, Show)

data Included
  = IncludedCredits (Maybe Scientific) (Maybe Scientific) (Maybe Period)
  | IncludedLegacy (Maybe LegacyLimit) (Maybe LegacyLimit)
  | IncludedUnavailable
  deriving (Eq, Show)

data Period = Period (Maybe WireTime) (Maybe WireTime)
  deriving (Eq, Show)

instance FromJSON Period where
  parseJSON = withObject "included credit period" $ \fields -> do
    from <- optional fields "from"
    untilTime <- optional fields "until"
    case (from, untilTime) of
      (Just start, Just end) -> checkInterval start end
      _ -> pure ()
    pure (Period from untilTime)

data LegacyLimit = LegacyLimit (Maybe Scientific) (Maybe WireTime)
  deriving (Eq, Show)

instance FromJSON LegacyLimit where
  parseJSON = withObject "legacy plan limit" $ \fields -> do
    percentage <- optional fields "remaining_percent"
    case percentage of
      Just value | coefficient value < 0 || exceeds100 value -> fail "remaining_percent outside 0–100"
      _ -> pure ()
    LegacyLimit percentage <$> optional fields "resets_at"

exceeds100 :: Scientific -> Bool
exceeds100 value
  | coefficient value == 0 = False
  | magnitude /= 3 = magnitude > 3
  | otherwise = value > 100
  where
    magnitude = toInteger (base10Exponent value) + toInteger (length (show (coefficient value)))

decodeBalance :: ReplyDecoder Balance
decodeBalance = decodeReply balanceFields $ \fields -> do
  included <- optional fields "included" >>= maybe (pure IncludedUnavailable) parseIncluded
  purchased <- optional fields "purchased" >>= maybe (pure Nothing) (`optional` "balance_usd")
  pure (Balance included purchased)
  where
    balanceFields = FixedFields []
      [ ("included", FixedFields ["balance_usd", "allowance_usd"]
          [("period", FixedFields ["from", "until"] []), ("session", legacyFields), ("weekly", legacyFields)])
      , ("purchased", FixedFields ["balance_usd"] [])
      ]
    legacyFields = FixedFields ["remaining_percent", "resets_at"] []
    parseIncluded :: Object -> Parser Included
    parseIncluded fields = do
      let has = any (`KeyMap.member` fields)
          credit = has ["balance_usd", "allowance_usd", "period"]
          legacy = has ["session", "weekly"]
      when (credit && legacy) (fail "ambiguous included plan")
      if credit then IncludedCredits
        <$> optional fields "balance_usd" <*> optional fields "allowance_usd" <*> optional fields "period"
      else if legacy then IncludedLegacy <$> optional fields "session" <*> optional fields "weekly"
      else pure IncludedUnavailable

{-# LANGUAGE NoImplicitPrelude #-}
{-# LANGUAGE OverloadedStrings #-}

module Ollama.SystemOne
  ( systemOneEndpoint
  , Questions, Question (..), parseQuestions, questionDefinitions
  , State, mkState, parseStateJSON
  , SystemOneKeepAlive, parseKeepAlive
  , Media, encodeMedia
  , SystemOneRequest, mkSystemOneRequest, encodeSystemOneRequest
  , SystemOneResponse (..), Answer (..), Usage (..), decodeSystemOneResponse
  ) where

import Prelude
  ( Bool (False, True), Either (Left, Right), Eq, Int, Integer, Maybe (Just, Nothing), Ordering (LT)
  , Show, String, abs, all, any, compare, dropWhile, either, elem, fail, fromInteger, length, max
  , maxBound, maybe, mempty, not, null, otherwise, pure, show, toInteger, traverse, ($), (.), (&&), (||)
  , (==), (/=), (<), (>), (<=), (>=), (+), (-), (*), (^), (<>), (<$>), (<*>), (>>=)
  )

import Control.Monad (unless, when)
import Data.Aeson.Decoding.Tokens (Tokens (TkArrayOpen, TkRecordOpen))
import Data.Aeson (Object, Value, withObject, (.:), (.:!))
import qualified Data.Aeson.Encoding as Encoding (encodingToLazyByteString, pair, pairs)
import qualified Data.Aeson.Key as Key (Key, fromText, toText)
import qualified Data.Aeson.KeyMap as KeyMap (KeyMap, elems, fromList, keys, lookup, member, null, size, toAscList)
import Data.Aeson.Types (Parser, parseEither)
import Data.ByteString (ByteString)
import qualified Data.ByteString.Base64 as Base64 (encode)
import qualified Data.ByteString.Lazy as LBS (ByteString)
import Data.Char (isSpace)
import Data.Foldable (foldl')
import Data.Int (Int64)
import Data.Scientific
  ( Scientific, base10Exponent, coefficient, toBoundedInteger )
import Data.Text (Text)
import qualified Data.Text as Text (all, pack)
import Data.Text.Encoding (decodeUtf8, decodeUtf8')
import Ollama.Internal.CheckedJSON (validateDocument)
import Ollama.Internal.ExactJSON (decodeExact)
import Ollama.GenerationFields (KeepAlive (..), field, keepAliveField)
import Ollama.JSON (CheckedObject, objectEncoding, validateObject)
import Ollama.Model (Model, mkModel, modelText)
import Text.Read (readMaybe)
import Ollama.Internal.JSONEndpoint (JSONEndpoint, postJSON)

systemOneEndpoint :: JSONEndpoint
systemOneEndpoint = postJSON "/v1/systemone"

-- Preserve the original validated object when encoding. A KeyMap does not
-- preserve the order in which the user wrote alternatives.
data Questions = Questions CheckedObject (KeyMap.KeyMap Question)

data Question
  = ChoiceQuestion Text (KeyMap.KeyMap (Maybe Text))
  | NoulQuestion Text (Maybe (Maybe Text, Maybe Text))
  | ScoreQuestion Text [Text]
  deriving (Eq, Show)

questionDefinitions :: Questions -> [(Text, Question)]
questionDefinitions (Questions _ definitions) =
  [(Key.toText key, question) | (key, question) <- KeyMap.toAscList definitions]

parseQuestions :: ByteString -> Either String Questions
parseQuestions input = do
  checked <- validateObject input
  value <- decodeExact input
  definitions <- parseEither (withObject "questions" parseDefinitions) value
  pure (Questions checked definitions)
  where
    parseDefinitions definitions = do
      unless (not (KeyMap.null definitions) && all (nonblank . Key.toText) (KeyMap.keys definitions))
        (fail "questions require nonblank names and at least one definition")
      traverse parseQuestion definitions

parseQuestion :: Value -> Parser Question
parseQuestion = withObject "question" $ \fields -> do
  onlyFields ["type", "instructions", "criteria"] fields
  kind <- fields .: "type"
  instructions <- fields .: "instructions"
  unless (nonblank instructions) (fail "instructions must be nonblank")
  case kind :: Text of
    "choice" -> do
      criteria <- fields .: "criteria"
      unless (KeyMap.size criteria >= 2) (fail "choice criteria require at least two alternatives")
      unless (all (nonblank . Key.toText) (KeyMap.keys criteria))
        (fail "choice criteria require nonblank keys")
      pure (ChoiceQuestion instructions criteria)
    "noul" -> NoulQuestion instructions <$> (fields .:! "criteria" >>= traverse parseNoulCriteria)
    "score" -> do
      criteria <- fields .: "criteria"
      unless (length criteria >= 2 && length criteria <= 10)
        (fail "score criteria require 2–10 descriptions")
      pure (ScoreQuestion instructions criteria)
    _ -> fail "expected choice, noul or score"
  where
    parseNoulCriteria = withObject "noul criteria" $ \fields -> do
      onlyFields ["true", "false"] fields
      (,) <$> fields .:! "true" <*> fields .:! "false"

onlyFields :: [Key.Key] -> Object -> Parser ()
onlyFields allowed fields =
  unless (all (`elem` allowed) (KeyMap.keys fields)) (fail "unexpected field")

sameKeys :: KeyMap.KeyMap a -> KeyMap.KeyMap b -> Bool
sameKeys left right =
  KeyMap.size left == KeyMap.size right && all (`KeyMap.member` right) (KeyMap.keys left)

nonblank :: Text -> Bool
nonblank = not . Text.all isSpace

newtype State = State Text

mkState :: Text -> Maybe State
mkState value
  | nonblank value = Just (State value)
  | otherwise = Nothing

parseStateJSON :: ByteString -> Either String State
parseStateJSON input = do
  tokens <- validateDocument input
  case tokens of
    TkRecordOpen _ -> state
    TkArrayOpen _ -> state
    _ -> Left "expected a JSON object or array"
  where
    state = State <$> either (Left . show) Right (decodeUtf8' input)

data SystemOneKeepAlive = Residency KeepAlive | KeepAliveSeconds Int64
  deriving (Eq, Show)

parseKeepAlive :: String -> Either String SystemOneKeepAlive
parseKeepAlive "0" = Right (Residency UnloadImmediately)
parseKeepAlive "-1" = Right (Residency KeepIndefinitely)
parseKeepAlive input
  | null input || all isSpace input = Left "keep-alive requires a duration or seconds"
  | decimal input
  , length significant <= 19
  , Just seconds <- readMaybe significantOrZero :: Maybe Integer
  , seconds <= toInteger (maxBound :: Int64) = Right (KeepAliveSeconds (fromInteger seconds))
  | decimal input || negativeSeconds input = Left "keep-alive seconds out of range"
  | otherwise = Right (Residency (KeepAliveString (Text.pack input)))
  where
    decimal value = not (null value) && all (\c -> '0' <= c && c <= '9') value
    negativeSeconds ('-' : value) = decimal value
    negativeSeconds _ = False
    significant = dropWhile (== '0') input
    significantOrZero = if null significant then "0" else significant

newtype Media = Media Text

encodeMedia :: ByteString -> Media
encodeMedia = Media . decodeUtf8 . Base64.encode

data SystemOneRequest = SystemOneRequest Model State Questions [Media] (Maybe SystemOneKeepAlive)

mkSystemOneRequest :: Model -> State -> Questions -> [Media] -> Maybe SystemOneKeepAlive -> SystemOneRequest
mkSystemOneRequest = SystemOneRequest

encodeSystemOneRequest :: SystemOneRequest -> LBS.ByteString
encodeSystemOneRequest (SystemOneRequest model (State state) (Questions checked _) images keepAlive) =
  Encoding.encodingToLazyByteString $ Encoding.pairs $
    field "model" (modelText model) <> field "state" state
    <> Encoding.pair "questions" (objectEncoding checked)
    <> (if null images then mempty else field "images" [encoded | Media encoded <- images])
    <> maybe mempty encodeResidency keepAlive
  where
    encodeResidency (Residency value) = keepAliveField value
    encodeResidency (KeepAliveSeconds seconds) = field "keep_alive" seconds

data SystemOneResponse = SystemOneResponse
  { systemOneModel :: Model
  , systemOneAnswers :: [(Text, Answer)]
  , systemOneUsage :: Usage
  }
  deriving (Eq, Show)

data Answer
  = ChoiceAnswer Text [(Text, Scientific)] Scientific
  | NoulAnswer Scientific
  | ScoreAnswer Scientific [Text] [Scientific] Scientific
  deriving (Eq, Show)

data Usage = Usage
  { inputTokens :: Int64
  , outputTokens :: Int64
  }
  deriving (Eq, Show)

decodeSystemOneResponse :: SystemOneRequest -> ByteString -> Either String (Either Text SystemOneResponse)
decodeSystemOneResponse (SystemOneRequest _ _ (Questions _ questions) _ _) input =
  decodeExact input >>= parseEither (withObject "System One response" parseResponse)
  where
    parseResponse fields
      | KeyMap.member "error" fields = do
          when (any (`KeyMap.member` fields) ["model", "answers", "usage"])
            (fail "provider error object contains answer fields")
          Left <$> fields .: "error"
      | otherwise = do
          model <- fields .: "model" >>= maybe (fail "expected a nonblank model") pure . mkModel
          answers <- fields .: "answers"
          unless (sameKeys answers questions)
            (fail "answer names must match the requested question names")
          parsed <- traverse (parseNamed answers) (KeyMap.toAscList questions)
          usage <- fields .: "usage" >>= parseUsage
          pure (Right (SystemOneResponse model parsed usage))

    parseNamed answers (key, question) = do
      value <- answers .: key
      answer <- withObject "answer" (parseAnswer question) value
      pure (Key.toText key, answer)

parseUsage :: Value -> Parser Usage
parseUsage = withObject "usage" $ \fields ->
  Usage <$> count fields "input_tokens" <*> count fields "output_tokens"
  where
    count fields key = do
      value <- fields .: key :: Parser Scientific
      let mantissa = coefficient value
          magnitude = toInteger (length (show mantissa)) + toInteger (base10Exponent value)
      if mantissa == 0 then pure 0
        else if mantissa < 0 || magnitude < 1 || magnitude > 19 then invalidCount
        else maybe invalidCount pure (toBoundedInteger value)
    invalidCount = fail "usage must contain nonnegative integer counts"

parseAnswer :: Question -> Object -> Parser Answer
parseAnswer question fields = case question of
  ChoiceQuestion _ criteria -> do
    checkKind "choice" ["noul", "score", "legend"]
    choice <- fields .: "choice"
    probabilities <- fields .: "probabilities"
    unless (sameKeys probabilities criteria)
      (fail "choice probabilities must match the configured alternatives")
    checkDistribution (KeyMap.elems probabilities)
    selected <- maybe (fail "choice must identify a configured alternative") pure
      (KeyMap.lookup (Key.fromText choice) probabilities)
    unless (all (\value -> compareProbability selected value /= LT) (KeyMap.elems probabilities))
      (fail "choice must identify a highest-probability alternative")
    confidence <- probabilityField "confidence"
    pure (ChoiceAnswer choice [(Key.toText key, p) | (key, p) <- KeyMap.toAscList probabilities] confidence)
  NoulQuestion {} -> do
    checkKind "noul" ["choice", "score", "legend", "probabilities", "confidence"]
    NoulAnswer <$> probabilityField "noul"
  ScoreQuestion _ criteria -> do
    checkKind "score" ["choice", "noul"]
    score <- fields .: "score"
    unless (withinRange (length criteria - 1) score) (fail "score is outside the configured scale")
    let indices = [Key.fromText (Text.pack (show index)) | index <- [0 .. length criteria - 1]]
        expectedKeys = KeyMap.fromList [(key, ()) | key <- indices]
    legendFields <- fields .: "legend"
    unless (sameKeys legendFields expectedKeys) (fail "score legend must cover the configured indices")
    legend <- traverse (legendFields .:) indices
    unless (legend == criteria) (fail "score legend must match the ordered scale")
    probabilityFields <- fields .: "probabilities"
    unless (sameKeys probabilityFields expectedKeys) (fail "score probabilities must cover the configured indices")
    probabilities <- traverse (probabilityFields .:) indices
    checkDistribution probabilities
    ScoreAnswer score legend probabilities <$> probabilityField "confidence"
  where
    probabilityField key = fields .: key >>= checkProbability
    checkKind expected otherFields = do
      actual <- fields .: "type" :: Parser Text
      unless (actual == expected) (fail "answer type must match the requested question")
      when (any (`KeyMap.member` fields) otherFields) (fail "answer mixes question types")

-- Range checks have established nonnegative values. Compare magnitudes first,
-- then align coefficient lengths only. The JSON coefficient digit limit bounds
-- this arithmetic even when the native decimal exponents are enormous.
compareProbability :: Scientific -> Scientific -> Ordering
compareProbability left right
  | leftCoefficient == 0 || rightCoefficient == 0 = compare leftCoefficient rightCoefficient
  | leftMagnitude /= rightMagnitude = compare leftMagnitude rightMagnitude
  | otherwise = compare
      (leftCoefficient * 10 ^ max 0 (rightDigits - leftDigits))
      (rightCoefficient * 10 ^ max 0 (leftDigits - rightDigits))
  where
    leftCoefficient = coefficient left
    rightCoefficient = coefficient right
    leftDigits = length (show leftCoefficient)
    rightDigits = length (show rightCoefficient)
    leftMagnitude = toInteger leftDigits + toInteger (base10Exponent left)
    rightMagnitude = toInteger rightDigits + toInteger (base10Exponent right)

checkProbability :: Scientific -> Parser Scientific
checkProbability value
  | withinRange 1 value = pure value
  | otherwise = fail "probability or confidence is outside [0, 1]"

-- Bounds are single digit integers. Compare digit magnitudes before doing
-- arithmetic so a short mantissa with a huge exponent cannot cause huge work.
withinRange :: Int -> Scientific -> Bool
withinRange upper value
  | mantissa == 0 = True
  | mantissa < 0 = False
  | magnitude < 1 = True
  | magnitude > 1 = False
  | otherwise = mantissa <= toInteger upper * 10 ^ (digits - 1)
  where
    mantissa = coefficient value
    digits = length (show mantissa)
    magnitude = toInteger digits + toInteger (base10Exponent value)

-- Includes the provider's documented 0.9999 total from rounded probabilities.
-- Both boundaries are inclusive and compared in decimal arithmetic.
distributionRoundingTolerance :: Scientific
distributionRoundingTolerance = 0.0001

checkDistribution :: [Scientific] -> Parser ()
checkDistribution probabilities = do
  _ <- traverse checkProbability probabilities
  let total = foldl' addProbability 0 probabilities
  unless (abs (total - 1) <= distributionRoundingTolerance) (fail "probabilities must sum to one")
  where
    -- Keep the exponent span bounded. With the JSON coefficient and value
    -- limits, the combined omitted mass is below 10^(-506).
    addProbability total value
      | coefficient value == 0 || base10Exponent value < -1024 = total
      | otherwise = total + value

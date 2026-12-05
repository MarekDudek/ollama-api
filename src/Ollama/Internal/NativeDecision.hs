{-# LANGUAGE NoImplicitPrelude #-}
{-# LANGUAGE OverloadedStrings #-}

module Ollama.Internal.NativeDecision
  ( NativeSystemOneRequest, NativeSystemOneReply (..), NativeSystemOneAnswer (..)
  , nativeSystemOneRequest, nativeSystemOneFromRequest, encodeNativeSystemOne, decodeNativeSystemOne
  ) where

import Control.Monad (unless, when)
import Data.Aeson (Key, Object, Value (String), withObject, (.:), (.:?))
import Data.Aeson.Decoding.ByteString (bsToTokens)
import Data.Aeson.Decoding.Tokens (Tokens (TkText))
import qualified Data.Aeson.Encoding as Encoding (encodingToLazyByteString, pairs, unsafeToEncoding)
import qualified Data.Aeson.Key as Key (fromText, toText)
import qualified Data.Aeson.KeyMap as KeyMap (KeyMap, fromList, keys, lookup, member, null, size)
import Data.Aeson.Types (Parser, parseEither)
import Data.ByteString (ByteString)
import qualified Data.ByteString as BS (drop, dropEnd, length, take)
import qualified Data.ByteString.Builder as Builder (byteString)
import qualified Data.ByteString.Char8 as Char8 (dropWhile, uncons)
import qualified Data.ByteString.Lazy as LBS (ByteString, drop, fromStrict, toStrict)
import Data.Char (isSpace)
import Data.Foldable (foldl')
import Data.Int (Int64)
import Data.Scientific (Scientific, base10Exponent, coefficient, normalize, toBoundedInteger)
import Data.Text (Text)
import qualified Data.Text as Text (all, dropAround, pack)
import Ollama.GenerationFields (field)
import Ollama.Internal.CheckedJSON (checkStructure, jsonSpace)
import Ollama.Internal.ExactJSON (decodeExact, rewriteExactObject)
import Ollama.Model (Model, mkModel)
import Ollama.Reply (FixedFields (..), Reply, decodeReply, nonnegative, optional)
import Ollama.SystemOne
  ( Media, Question (..), SystemOneKeepAlive, SystemOneRequest
  , Usage (..), encodeSystemOneRequest, mkSystemOneRequest, parseQuestions, parseStateJSON, questionDefinitions
  )
import Prelude
  ( Bool, Char, Either (Left, Right), Eq, Maybe (Just, Nothing), Ordering (LT)
  , Show, String, abs, all, any, compare, elem, fail, fromInteger, length, lookup, max, maybe, not, otherwise
  , pure, reverse, show, toInteger, traverse
  , (.), (&&), (||), (==), (/=), (<), (>), (<=), (>=), (+), (-), (*), (^), (<>), (<$>), (<*>), (=<<), (>>=)
  )

-- | Decision request with its question-bound decoder and the encoded payload.
data NativeSystemOneRequest = NativeSystemOneRequest LBS.ByteString (Either String [(Key, AnswerBinding)])

data AnswerBinding
  = ChoiceBinding [Key]
  | NoulBinding
  | ScoreBinding [Value]

-- | Decision answers and usage, with the optional cached prompt count.
data NativeSystemOneReply = NativeSystemOneReply
  { nativeDecisionModel :: Model
  , nativeDecisionAnswers :: [(Text, NativeSystemOneAnswer)]
  , nativeDecisionUsage :: Usage
  , nativeDecisionCachedTokens :: Maybe Int64
  }
  deriving (Eq, Show)

-- | Answers indexed by the submitted alternatives or scale levels.
data NativeSystemOneAnswer
  = NativeChoiceAnswer Text [(Text, Scientific)] Scientific
  | NativeNoulAnswer Scientific
  -- | Score, legend values in scale order, probabilities in scale order, and confidence.
  | NativeScoreAnswer Scientific [Value] [Scientific] Scientific
  deriving (Eq, Show)

-- | Preserve the payload of a request built with 'mkSystemOneRequest'.
nativeSystemOneFromRequest :: SystemOneRequest -> NativeSystemOneRequest
nativeSystemOneFromRequest request = bindRequest Nothing (encodeSystemOneRequest request)

-- | Build from checked JSON state and a question object with optional JSON
-- instructions. Choice and noul support JSON descriptions. Choice needs at
-- least one alternative, and a score scale may have 1–255 JSON values.
-- The server applies its renderer-specific limits.
nativeSystemOneRequest :: Model -> ByteString -> ByteString -> [Media] -> Maybe SystemOneKeepAlive
  -> Either String NativeSystemOneRequest
nativeSystemOneRequest model state questions images keepAlive = do
  _ <- decodeExact state
  definitions <- parseEither (withObject "questions" parseDefinitions) =<< decodeExact questions
  -- Reuse the legacy encoder for model, images and keep-alive. The
  -- checked native values replace the placeholders before sending.
  templateState <- parseStateJSON "[]"
  templateQuestions <- parseQuestions "{\"template\":{\"type\":\"noul\",\"instructions\":\"template\"}}"
  let template = mkSystemOneRequest model templateState templateQuestions images keepAlive
      wireValue = Encoding.unsafeToEncoding . Builder.byteString
      replacements = KeyMap.fromList [("state", wireValue state), ("questions", wireValue questions)]
  wire <- rewriteExactObject (\_ -> pure replacements) (LBS.toStrict (encodeSystemOneRequest template))
  pure (bindRequest (Just definitions) (LBS.fromStrict wire))
  where
    parseDefinitions definitions = do
      unless (not (KeyMap.null definitions) && all (nonblank . Key.toText) (KeyMap.keys definitions))
        (fail "questions require nonblank names and at least one definition")
      traverse (withObject "question" parseQuestion) definitions
    parseQuestion entry = do
      onlyFields ["type", "instructions", "criteria"] entry
      kind <- entry .: "type" :: Parser Text
      -- Instructions and descriptions stay in the original JSON for the
      -- renderer. Binding uses the answer type, choice keys or score scale.
      case kind of
        "choice" -> do
          criteria <- entry .: "criteria" :: Parser Object
          let keys = KeyMap.keys criteria
          when (KeyMap.null criteria) (fail "choice criteria require at least one alternative")
          unless (all (not . Text.all goSpace . Key.toText) keys) (fail "choice criteria require nonblank keys")
          pure (ChoiceBinding keys)
        "noul" -> do
          criteria <- entry .:? "criteria" :: Parser (Maybe Object)
          maybe (pure ()) (onlyFields ["true", "false"]) criteria
          pure NoulBinding
        "score" -> do
          criteria <- entry .: "criteria"
          when (length criteria < 1 || length criteria > 255) (fail "score criteria require 1–255 descriptions")
          pure (ScoreBinding criteria)
        _ -> fail "expected choice, noul or score"
    onlyFields allowed fields =
      unless (all (`elem` allowed) (KeyMap.keys fields)) (fail "unexpected field")
    nonblank = not . Text.all isSpace

bindRequest :: Maybe (KeyMap.KeyMap AnswerBinding) -> LBS.ByteString -> NativeSystemOneRequest
bindRequest parsed wire = NativeSystemOneRequest wire binding
  where
    binding = do
      rawQuestions <- memberBytes "questions" (LBS.toStrict wire)
      entries <- orderedMembers rawQuestions
      definitions <- maybe (legacyDefinitions rawQuestions) Right parsed
      traverse (bindQuestion definitions) entries
    bindQuestion definitions (name, raw) = case KeyMap.lookup name definitions of
      Nothing -> Left "missing System One question definition"
      Just (ChoiceBinding _) -> do
        criteria <- memberBytes "criteria" raw
        alternatives <- orderedMembers criteria
        pure (name, ChoiceBinding [key | (key, _) <- alternatives])
      Just question -> pure (name, question)
    legacyDefinitions raw = do
      questions <- parseQuestions raw
      pure (KeyMap.fromList [(Key.fromText name, answerBinding question) | (name, question) <- questionDefinitions questions])
    answerBinding question = case question of
      ChoiceQuestion _ criteria -> ChoiceBinding (KeyMap.keys criteria)
      NoulQuestion {} -> NoulBinding
      ScoreQuestion _ criteria -> ScoreBinding [String label | label <- criteria]

-- Stop at the requested member. In particular, reply binding doesn't need
-- to tokenize the images array that follows questions in the encoded request.
memberBytes :: Key -> ByteString -> Either String ByteString
memberBytes key = findMember . afterDelimiter
  where
    findMember members = case bsToTokens members of
      TkText name afterKey -> do
        (value, rest) <- readMemberValue afterKey
        if Key.fromText name == key
          then Right value
          else case Char8.uncons rest of
            Just (',', next) -> findMember (Char8.dropWhile jsonSpace next)
            _ -> missing
      _ -> missing
    missing = Left "missing System One request member"

-- Both builders supply checked JSON. Read question and alternative keys
-- directly from the encoded objects to recover their submitted order.
orderedMembers :: ByteString -> Either String [(Key, ByteString)]
orderedMembers = collect [] . afterDelimiter
  where
    collect entries members = case bsToTokens members of
      TkText name afterKey -> do
        (value, rest) <- readMemberValue afterKey
        let nextEntries = (Key.fromText name, value) : entries
        case Char8.uncons rest of
          Just (',', next) -> collect nextEntries (Char8.dropWhile jsonSpace next)
          Just ('}', _) -> Right (reverse nextEntries)
          _ -> Left "invalid System One request object"
      _ -> Left "invalid System One request object"

afterDelimiter :: ByteString -> ByteString
afterDelimiter = Char8.dropWhile jsonSpace . BS.drop 1 . Char8.dropWhile jsonSpace

readMemberValue :: ByteString -> Either String (ByteString, ByteString)
readMemberValue afterKey = do
  let start = afterDelimiter afterKey
  rest <- checkStructure (bsToTokens start)
  pure (BS.take (BS.length start - BS.length rest) start, Char8.dropWhile jsonSpace rest)

encodeNativeSystemOne :: Maybe Text -> NativeSystemOneRequest -> LBS.ByteString
encodeNativeSystemOne runner (NativeSystemOneRequest wire _) = case runner of
  Nothing -> wire
  Just selected ->
    -- Both encoders produce a nonempty object with no outer whitespace.
    let prefix = LBS.toStrict (Encoding.encodingToLazyByteString (Encoding.pairs (field "runner" selected)))
    in LBS.fromStrict (BS.dropEnd 1 prefix <> ",") <> LBS.drop 1 wire

decodeNativeSystemOne :: NativeSystemOneRequest -> ByteString
  -> Either String (Either Text (Reply NativeSystemOneReply))
decodeNativeSystemOne (NativeSystemOneRequest _ binding) bytes = do
  questions <- binding
  decoded <- decodeReply fields (parseResponse questions) bytes
  case decoded of
    Left message -> decodeExact bytes >>= parseEither (withObject "System One error" (parseError message))
    Right reply -> pure (Right reply)
  where
    fields = FixedFields ["model", "prompt_eval_cached_count"]
      [ ("answers", FixedFields [] [])
      , ("usage", FixedFields ["input_tokens", "output_tokens"] [])
      ]
    parseError message o = do
      when (any (`KeyMap.member` o) ["model", "answers", "usage", "prompt_eval_cached_count"])
        (fail "provider error object contains answer fields")
      pure (Left message)

parseResponse :: [(Key, AnswerBinding)] -> Object -> Parser NativeSystemOneReply
parseResponse questions fields = do
  model <- fields .: "model" >>= maybe (fail "expected a nonblank model") pure . mkModel
  answers <- fields .: "answers"
  unless (coversKeys answers [key | (key, _) <- questions])
    (fail "answer names must match the requested question names")
  ordered <- traverse (namedAnswer answers) questions
  usage <- fields .: "usage" >>= withObject "usage" parseUsage
  cached <- traverse nonnegative =<< optional fields "prompt_eval_cached_count"
  pure (NativeSystemOneReply model ordered usage cached)
  where
    namedAnswer answers (key, question) = do
      answer <- answers .: key >>= withObject "answer" (parseAnswer question)
      pure (Key.toText key, answer)
    parseUsage usage = Usage <$> count usage "input_tokens" <*> count usage "output_tokens"
    count usage key = do
      value <- usage .: key
      let mantissa = coefficient value
          magnitude = toInteger (length (show mantissa)) + toInteger (base10Exponent value)
          invalid = fail "usage must contain nonnegative integer counts"
      if mantissa == 0 then pure 0
        else if mantissa < 0 || magnitude < 1 || magnitude > 19 then invalid
        else maybe invalid pure (toBoundedInteger value)

coversKeys :: KeyMap.KeyMap a -> [Key] -> Bool
coversKeys fields keys = KeyMap.size fields == length keys && all (`KeyMap.member` fields) keys

parseAnswer :: AnswerBinding -> Object -> Parser NativeSystemOneAnswer
parseAnswer binding fields = case binding of
  ChoiceBinding keys -> do
    checkKind "choice" ["noul", "score", "legend"]
    choice <- fields .: "choice"
    probabilities <- fields .: "probabilities"
    unless (coversKeys probabilities keys)
      (fail "choice probabilities must match the configured alternatives")
    pairs <- traverse (\key -> (,) key <$> probabilities .: key) keys
    checkDistribution [p | (_, p) <- pairs]
    selected <- maybe (fail "choice must identify a configured alternative") pure
      (lookup (Key.fromText choice) pairs)
    unless (all (\(_, p) -> compareProbability selected p /= LT) pairs)
      (fail "choice must identify a highest-probability alternative")
    confidence <- probabilityField "confidence"
    pure (NativeChoiceAnswer choice [(Key.toText key, p) | (key, p) <- pairs] confidence)
  NoulBinding -> do
    checkKind "noul" ["choice", "score", "legend", "probabilities", "confidence"]
    NativeNoulAnswer <$> probabilityField "noul"
  ScoreBinding criteria -> do
    checkKind "score" ["choice", "noul"]
    score <- fields .: "score"
    let lastIndex = length criteria - 1
        indices = [Key.fromText (Text.pack (show index)) | index <- [0 .. lastIndex]]
        upper = fromInteger (toInteger lastIndex)
        -- Allow for float64 rounding in the probability sum, normalization,
        -- and weighted sum. The relative allowance scales with the level count.
        roundedUpper = upper + upper * (upper + 1) * 5e-16
    unless (withinRange roundedUpper score) (fail "score is outside the configured scale")
    legendFields <- fields .: "legend"
    unless (coversKeys legendFields indices) (fail "score legend must cover the configured indices")
    legend <- traverse (legendFields .:) indices
    -- For string-only scales, renderers either preserve the labels or trim
    -- them (Strands). For other scales they can preserve JSON (Clef) or
    -- render it as strings (Kev), so bind those legends by index.
    case traverse stringLabel criteria of
      Just labels -> unless (legend == criteria || legend == [String (Text.dropAround goSpace label) | label <- labels])
        (fail "score legend must match the ordered scale")
      Nothing -> pure ()
    probabilityFields <- fields .: "probabilities"
    unless (coversKeys probabilityFields indices) (fail "score probabilities must cover the configured indices")
    probabilities <- traverse (probabilityFields .:) indices
    checkDistribution probabilities
    NativeScoreAnswer score legend probabilities <$> probabilityField "confidence"
  where
    stringLabel (String label) = Just label
    stringLabel _ = Nothing
    probabilityField key = fields .: key >>= checkProbability
    checkKind expected otherFields = do
      actual <- fields .: "type" :: Parser Text
      unless (actual == expected) (fail "answer type must match the requested question")
      when (any (`KeyMap.member` fields) otherFields) (fail "answer mixes question types")

-- Go strings.TrimSpace uses the Unicode White_Space property.
goSpace :: Char -> Bool
goSpace c =
  ('\x09' <= c && c <= '\x0D') || ('\x2000' <= c && c <= '\x200A')
    || c `elem` [' ', '\x85', '\xA0', '\x1680', '\x2028', '\x2029', '\x202F', '\x205F', '\x3000']

-- Compare by magnitude before aligning coefficients. The exact JSON
-- coefficient limit bounds the work even for extreme decimal exponents.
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

withinRange :: Scientific -> Scientific -> Bool
withinRange upper value =
  coefficient value >= 0 && compareProbability upper value /= LT

checkProbability :: Scientific -> Parser Scientific
checkProbability value
  | withinRange 1 value = pure value
  | otherwise = fail "probability or confidence is outside [0, 1]"

checkDistribution :: [Scientific] -> Parser ()
checkDistribution probabilities = do
  _ <- traverse checkProbability probabilities
  let total = foldl' addProbability 0 probabilities
      count = length probabilities
      -- Kev rounds each alternative to the nearest multiple of 0.0001
      -- and supports at most 255 alternatives.
      tolerance
        | count <= 255 && all onKevGrid probabilities =
            max 0.0001 (fromInteger (toInteger count) * 0.00005)
        | otherwise = 0.0001
  unless (abs (total - 1) <= tolerance) (fail "probabilities must sum to one")
  where
    onKevGrid value = coefficient value == 0 || base10Exponent (normalize value) >= (-4)

    -- Bound the exponent span. Under the checked JSON limits the total
    -- omitted probability mass is below 10^(-506).
    addProbability total value
      | coefficient value == 0 || base10Exponent value < -1024 = total
      | otherwise = total + value

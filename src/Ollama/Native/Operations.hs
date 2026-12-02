{-# LANGUAGE BangPatterns #-}
{-# LANGUAGE NoImplicitPrelude #-}
{-# LANGUAGE OverloadedStrings #-}

-- | Bind exact request bytes or upload digest metadata to a matching status
-- and response view. Build inputs with "Ollama.Native.Contracts" and split
-- NDJSON with "Ollama.Native.Framing". HTTP execution, credentials, raw
-- relay and file uploads belong to the application. A shared effectful
-- executor with @Client@, @runSingle@ and @runStream@ is future design.
module Ollama.Native.Operations
  ( PreparedSingle, PreparedStream, PreparedUpload
  , RequestHead, requestMethod, requestPath, requestQuery, requestDestination, requestContentType
  , RequestIdentity (..), requestIdentity
  , Destination (..), BodyBytes (..), SingleBody (..), Record (..)
  , singleRequest, streamRequest, uploadRequest
  , singleResponse, streamResponse, uploadResponse, interpretBody, decodeNativeError
  , prepareChat, prepareChatStream, prepareGenerate, prepareGenerateStream
  , prepareNativeChat, prepareNativeChatStream, prepareNativeGenerate, prepareNativeGenerateStream
  , prepareEmbed, prepareEmbedWithRunner, prepareLegacyEmbeddings, prepareBlobHead, prepareBlobUpload
  , prepareRootHead, prepareRoot, prepareVersionHead, prepareTagsHead, prepareStatus
  , prepareTags, prepareShow, preparePS, prepareVersion
  , prepareNativeTags, prepareNativePS
  , prepareTagsDiscovery, prepareShowDiscovery
  , prepareCreate, prepareCreateStream, preparePull, preparePullStream, preparePush, preparePushStream
  , prepareCopy, prepareDelete
  , prepareSystemOne, prepareNativeSystemOne, prepareUsage, prepareBalance, prepareWebSearch, prepareWebFetch
  , prepareMe, prepareSignout, prepareDisconnect
  , prepareWebSearchExperimental, prepareWebFetchExperimental, prepareModelRecommendations
  ) where

import Data.Aeson (Key, Object, Value (Null, Object, String), withObject, (.:), (.:?))
import qualified Data.Aeson as Aeson (toEncoding)
import Data.Aeson.Decoding.ByteString (bsToTokens)
import Data.Aeson.Decoding.Tokens
  ( Number (NumDecimal, NumInteger, NumScientific), TkArray (TkArrayEnd, TkItem)
  , Tokens (TkArrayOpen, TkNumber, TkRecordOpen, TkText)
  )
import qualified Data.Aeson.Encoding as Encoding (Encoding, encodingToLazyByteString, list, pair, pairs, unsafeToEncoding)
import qualified Data.Aeson.KeyMap as KeyMap (lookup, member)
import Data.Aeson.Types (Parser, parseEither, parseMaybe)
import Data.ByteString (ByteString)
import qualified Data.ByteString as BS (drop, isPrefixOf, length, null, take)
import qualified Data.ByteString.Base64 as Base64 (encode)
import qualified Data.ByteString.Builder as Builder (byteString)
import qualified Data.ByteString.Char8 as Char8 (dropWhile, dropWhileEnd, uncons)
import qualified Data.ByteString.Lazy as LBS (ByteString, toStrict)
import Data.Char (isHexDigit)
import Data.Int (Int64)
import qualified Data.List.NonEmpty as NonEmpty (length, toList)
import Data.Scientific (toRealFloat)
import Data.Text (Text)
import qualified Data.Text as Text (all, length, null, splitOn, strip)
import Data.Text.Encoding (decodeUtf8, encodeUtf8)
import qualified Ollama.Account as Account
  ( Usage (..), UsageBucket (..), UsageMetrics (..), UsageSummary (..)
  , balanceEndpoint, decodeBalance, decodeUsage, encodeUsageQuery, usageEndpoint
  )
import Ollama.BlobDigest
  ( blobCheckMethod, blobContentType, blobPath, blobPresenceStatuses, blobUploadMethod, blobUploadStatuses )
import qualified Ollama.Chat as Chat (chatPath)
import qualified Ollama.Delete as Delete (deleteContentType, deleteMethod, deletePath, deleteSuccessStatus, encodeDeleteRequest)
import qualified Ollama.Embed as Embed (embedEndpoint)
import qualified Ollama.Generate as Generate (generateEndpoint)
import Ollama.GenerationFields (field, keepAliveField, optional, optionsField)
import Ollama.Internal.CheckedJSON (checkStructure, jsonSpace)
import Ollama.Internal.ExactJSON (decodeExact)
import Ollama.Internal.JSONEndpoint
  ( JSONEndpoint, endpointContentType, endpointMethod, endpointPath, endpointSuccessStatus, getJSON, postJSON )
import Ollama.Internal.NativeDecision (decodeNativeSystemOne, encodeNativeSystemOne)
import Ollama.Internal.NativeInference
  ( decodeChat, decodeChatReply, decodeGenerate, decodeGenerateReply, encodeChat, encodeGenerate )
import Ollama.Internal.NativeModels
  ( decodeNativePS, decodeNativeTags, decodeShowDiscovery, decodeShowResult, decodeTagsDiscovery, encodeShowInput )
import qualified Ollama.Models as Models (decodeModels, decodeRunning, modelsEndpoint, runningEndpoint, showEndpoint)
import qualified Ollama.Native as Native
  ( Transfer (Pull, Push), completeProgress, copyEndpoint, createEndpoint, decodeCopy, decodeProgress, decodeVersion
  , encodeCopy, encodeCreate, encodeTransfer, transferEndpoint, versionEndpoint
  )
import Ollama.Native.Contracts
  ( AvailableModel, Balance, BlobDigest, BlobPresence, BlobUpload, ChatFinal (..), ChatInput, ChatOptions (..), ChatPart
  , CloudStatus (CloudStatus)
  , CopyRequest, CopyStatus, CreateConfig, DeleteRequest
  , Destination (..), EmbedInput (..), EmbedItem (..), EmbedMetrics (..), EmbedOptions (..), EmbedRequest, EncodedKeyError (..)
  , EmbedTarget (..), Embeddings (..), GenerateFinal (..), GenerateInput, GenerateOptions (..)
  , GeneratePart, InferenceControls, InferenceOptions (inferenceLogprobs), InferenceReply (..)
  , InputError (..), MediaItem, Metrics, NativeError (..), NativeGenerateFinal (..), NativeRunningModel
  , NativeSystemOneReply, NativeSystemOneRequest, NativeTag, NativeToolDefinition, NonEmptyText
  , FetchRequest, FetchResult, Model, Progress, ProtocolError (..), PullInput (..), PushInput (..)
  , LegacyEmbeddings (..), LegacyEmbeddingsRequest (..)
  , ModelRecommendation (..), ModelRecommendations (..), RecommendationThinking (..)
  , Reply, RequestIdentity (..), RunningModel, SearchRequest, SearchResult, ServerVersion
  , ServerReadiness (ServerReadiness), ServerStatus (ServerStatus)
  , ShowDiscoveryResult, ShowInput, ShowResult
  , SystemOneRequest, SystemOneResponse, TagDiscovery, TextInputs (..), UnexpectedStatus (..), Usage, UsageQuery
  , UserResponse (..)
  , chatInputFields, defaultInferenceControls, embedRequestFields, generateInputFields
  , mediaItemFields, modelText, nonEmptyTextValue
  )
import qualified Ollama.Reply as Reply
  ( FixedFields (..), ReplyDecoder, decodeReply, nonnegative, optional, replyFields, replyValue )
import qualified Ollama.SystemOne as SystemOne (decodeSystemOneResponse, encodeSystemOneRequest, systemOneEndpoint)
import qualified Ollama.Web as Web (decodeFetch, decodeSearch, encodeFetch, encodeSearch, fetchEndpoint, searchEndpoint)
import Prelude
  ( Bool (False, True), Double, Either (Left, Right), Eq, Int, Maybe (Just, Nothing), Show, String
  , all, any, either, elem, fail, fmap, foldMap, fromInteger, isInfinite, length, lookup, map, maybe, mempty, not, null
  , otherwise, pure, reverse, snd, traverse
  , ($), (.), (/=), (==), (<=), (>=), (+), (-), (<>), (<$), (<$>), (<*>), (=<<), (>>=), (&&), (||)
  )

-- | Request metadata. The path is origin-relative and the query is encoded
-- without a leading question mark.
data RequestHead = RequestHead Destination ByteString ByteString ByteString (Maybe ByteString)
  deriving (Eq, Show)

requestMethod :: RequestHead -> ByteString
requestMethod (RequestHead _ method _ _ _) = method

requestPath :: RequestHead -> ByteString
requestPath (RequestHead _ _ path _ _) = path

requestQuery :: RequestHead -> ByteString
requestQuery (RequestHead _ _ _ query _) = query

-- | The origin profile the caller resolves before sending the request.
requestDestination :: RequestHead -> Destination
requestDestination (RequestHead destination _ _ _ _) = destination

requestContentType :: RequestHead -> Maybe ByteString
requestContentType (RequestHead _ _ _ _ media) = media

-- | The route's identity requirement, without credential material.
requestIdentity :: RequestHead -> RequestIdentity
requestIdentity (RequestHead destination _ path _ _) = case destination of
  ConfiguredServer
    | path `elem` signedInPaths || keyPathPrefix `BS.isPrefixOf` path ->
        SignedInServerAccount
    | otherwise -> ConfiguredByExecutor
  OllamaCloud
    | path == endpointPath Models.modelsEndpoint -> PublicCloudCatalog
    | otherwise -> DirectCloudBearer
  where
    signedInPaths =
      [ endpointPath Account.usageEndpoint, endpointPath Account.balanceEndpoint
      , mePath, signoutPath, endpointPath webSearchExperimentalEndpoint, endpointPath webFetchExperimentalEndpoint
      ]

-- | An absent request body or the exact prepared JSON bytes.
data BodyBytes = NoBody | JSONBytes LBS.ByteString
  deriving (Eq, Show)

-- | The response body rule selected by the actual HTTP status. Use
-- 'interpretBody' to apply it to the delivered bytes.
data SingleBody a
  = RequiredBody (ByteString -> Either ProtocolError a)
    -- ^ Zero bytes yield 'MissingBody'.
  | OptionalBody a (ByteString -> Either ProtocolError a)
    -- ^ Zero bytes select the stored value. Other bytes are decoded.
  | RequireEmpty a
    -- ^ Zero bytes select the stored value. Other bytes yield 'UnexpectedBody'.

-- | Protocol evidence from one record. A terminal result can carry its own
-- delta in 'finalMessage' or 'finalOutput'. Handle that delta once and stop
-- interpreting the stream before any remaining bytes.
data Record part final = Progress part | Terminal final
  deriving (Eq, Show)

data PreparedSingle a = PreparedSingle RequestHead BodyBytes [(Int, SingleBody a)]

data PreparedStream part final = PreparedStream RequestHead BodyBytes Int
  (ByteString -> Either ProtocolError (Record part final))

-- | A blob upload contract whose request view carries metadata and a digest.
-- The caller supplies and verifies the actual upload source.
data PreparedUpload a = PreparedUpload RequestHead BlobDigest [(Int, SingleBody a)]

singleRequest :: PreparedSingle a -> (RequestHead, BodyBytes)
singleRequest (PreparedSingle request body _) = (request, body)

streamRequest :: PreparedStream part final -> (RequestHead, BodyBytes)
streamRequest (PreparedStream request body _ _) = (request, body)

uploadRequest :: PreparedUpload a -> (RequestHead, BlobDigest)
uploadRequest (PreparedUpload request digest _) = (request, digest)

-- | Select a response body rule using the actual status.
singleResponse :: PreparedSingle a -> Int -> Either UnexpectedStatus (SingleBody a)
singleResponse (PreparedSingle _ _ statuses) = acceptedStatus statuses

-- | Select a decoder using the actual status. Feed it one nonblank record at
-- a time. The application should report premature EOF when the stream ends
-- without terminal evidence.
streamResponse :: PreparedStream part final -> Int
  -> Either UnexpectedStatus (ByteString -> Either ProtocolError (Record part final))
streamResponse (PreparedStream _ _ accepted decode) status
  | status == accepted = Right decode
  | otherwise = Left (UnexpectedStatus status)

-- | Select the upload response body rule using the actual status.
uploadResponse :: PreparedUpload a -> Int -> Either UnexpectedStatus (SingleBody a)
uploadResponse (PreparedUpload _ _ statuses) = acceptedStatus statuses

acceptedStatus :: [(Int, a)] -> Int -> Either UnexpectedStatus a
acceptedStatus statuses status = maybe (Left (UnexpectedStatus status)) Right (lookup status statuses)

-- | Apply a selected body rule to the delivered bytes. JSON whitespace
-- counts as body bytes.
interpretBody :: SingleBody a -> ByteString -> Either ProtocolError a
interpretBody (RequiredBody decode) bytes
  | BS.null bytes = Left MissingBody
  | otherwise = decode bytes
interpretBody (OptionalBody empty decode) bytes
  | BS.null bytes = Right empty
  | otherwise = decode bytes
interpretBody (RequireEmpty value) bytes
  | BS.null bytes = Right value
  | otherwise = Left UnexpectedBody

-- | Decode an original native error body or NDJSON error record, including
-- @StatusCode@ and @Status@ from remote-model errors. Read the HTTP status
-- from the response separately. Local stream errors carry only @error@.
-- This decoder preserves the original error text. 'prepareMe',
-- 'prepareSignout', 'prepareDisconnect', 'prepareWebSearchExperimental' and
-- 'prepareWebFetchExperimental' redact provider errors at HTTP 200 and
-- their documented error statuses. 'prepareModelRecommendations' redacts
-- provider errors at HTTP 200.
--
-- With 'ConfiguredServer', 'prepareBalance' and 'prepareUsage' preserve
-- the provider text in 'ProviderError' for valid HTTP 200 error envelopes.
-- Their 'singleResponse' returns t'UnexpectedStatus' for other statuses,
-- including HTTP 401.
decodeNativeError :: ByteString -> Either ProtocolError NativeError
decodeNativeError bytes =
  either (Left . MalformedResponse) Right (decodeExact bytes >>= parseEither (withObject "native error" parse))
  where
    parse fields = NativeError <$> fields .: "error"
      <*> (traverse errorStatus =<< Reply.optional fields "StatusCode")
      <*> Reply.optional fields "Status"
      <*> Reply.optional fields "signin_url"
    errorStatus status
      | 400 <= status && status <= 599 = pure status
      | otherwise = fail "expected an HTTP error status"

chatEndpoint :: JSONEndpoint
chatEndpoint = postJSON Chat.chatPath

prepareChat :: Destination -> ChatInput -> PreparedSingle ChatFinal
prepareChat destination input =
  let !logprobs = chatProbabilityRequested input
  in prepareJSON destination chatEndpoint (encodeChat False defaultInferenceControls Nothing input)
       (RequiredBody (singleInference ChatFinal (decodeChat logprobs)))

prepareChatStream :: Destination -> ChatInput -> PreparedStream ChatPart ChatFinal
prepareChatStream destination input =
  let !logprobs = chatProbabilityRequested input
  in prepareJSONStream destination chatEndpoint (encodeChat True defaultInferenceControls Nothing input)
       (streamInference ChatFinal (decodeChat logprobs))

prepareGenerate :: Destination -> GenerateInput -> PreparedSingle GenerateFinal
prepareGenerate destination input =
  let !logprobs = generateProbabilityRequested input
  in prepareJSON destination Generate.generateEndpoint
       (encodeGenerate False defaultInferenceControls Nothing Nothing input)
       (RequiredBody (singleInference GenerateFinal (decodeGenerate logprobs)))

prepareGenerateStream :: Destination -> GenerateInput -> PreparedStream GeneratePart GenerateFinal
prepareGenerateStream destination input =
  let !logprobs = generateProbabilityRequested input
  in prepareJSONStream destination Generate.generateEndpoint
       (encodeGenerate True defaultInferenceControls Nothing Nothing input)
       (streamInference GenerateFinal (decodeGenerate logprobs))

-- | Opt into configured-server Chat controls and per-record remote origin metadata.
-- A supplied list of 'NativeToolDefinition's replaces the input's standard tool
-- list. 'Nothing' uses the input's tools. 'Just' @[]@ sends @"tools":[]@.
prepareNativeChat :: InferenceControls -> Maybe [NativeToolDefinition] -> ChatInput
  -> PreparedSingle (InferenceReply ChatFinal)
prepareNativeChat controls tools input =
  let !logprobs = chatProbabilityRequested input
  in prepareJSON ConfiguredServer chatEndpoint (encodeChat False controls tools input)
       (RequiredBody (singleInference (completeRemote ChatFinal) (decodeChatReply logprobs)))

-- | Streaming form of 'prepareNativeChat'.
prepareNativeChatStream :: InferenceControls -> Maybe [NativeToolDefinition] -> ChatInput
  -> PreparedStream (InferenceReply ChatPart) (InferenceReply ChatFinal)
prepareNativeChatStream controls tools input =
  let !logprobs = chatProbabilityRequested input
  in prepareJSONStream ConfiguredServer chatEndpoint (encodeChat True controls tools input)
       (streamInference (completeRemote ChatFinal) (decodeChatReply logprobs))

-- | Opt into configured-server Generate controls, an optional Go prompt
-- template override, an optional deprecated continuation token vector,
-- and remote origin metadata. Supply a previous t'NativeGenerateFinal'
-- context to continue generation. 'Nothing' omits @context@ and
-- 'Just' @[]@ sends an explicit empty array. The server rejects a template
-- override or nonempty context in raw mode.
prepareNativeGenerate :: InferenceControls -> Maybe NonEmptyText -> Maybe [Int64] -> GenerateInput
  -> PreparedSingle (InferenceReply NativeGenerateFinal)
prepareNativeGenerate controls template context input =
  let !logprobs = generateProbabilityRequested input
  in prepareJSON ConfiguredServer Generate.generateEndpoint (encodeGenerate False controls template context input)
       (RequiredBody (singleInference completeNativeGenerate (decodeGenerateReply logprobs)))

-- | Streaming form of 'prepareNativeGenerate'.
prepareNativeGenerateStream :: InferenceControls -> Maybe NonEmptyText -> Maybe [Int64] -> GenerateInput
  -> PreparedStream (InferenceReply GeneratePart) (InferenceReply NativeGenerateFinal)
prepareNativeGenerateStream controls template context input =
  let !logprobs = generateProbabilityRequested input
  in prepareJSONStream ConfiguredServer Generate.generateEndpoint (encodeGenerate True controls template context input)
       (streamInference completeNativeGenerate (decodeGenerateReply logprobs))

completeNativeGenerate :: InferenceReply GeneratePart -> (Metrics, Maybe [Int64]) -> InferenceReply NativeGenerateFinal
completeNativeGenerate reply (metrics, context) = completeRemote complete reply metrics
  where
    complete part measurements = NativeGenerateFinal (GenerateFinal part measurements) context

completeRemote :: (part -> Metrics -> final) -> InferenceReply part -> Metrics -> InferenceReply final
completeRemote complete reply metrics =
  reply {inferenceReplyValue = complete (inferenceReplyValue reply) metrics}

chatProbabilityRequested :: ChatInput -> Bool
chatProbabilityRequested input =
  let (_, _, options) = chatInputFields input in requestsLogprobs (chatInferenceOptions options)

generateProbabilityRequested :: GenerateInput -> Bool
generateProbabilityRequested input =
  let (_, _, _, options) = generateInputFields input in requestsLogprobs (generateInferenceOptions options)

requestsLogprobs :: InferenceOptions -> Bool
requestsLogprobs = maybe False (\_ -> True) . inferenceLogprobs

singleInference :: (part -> terminal -> final)
  -> (ByteString -> Either ProtocolError (part, Maybe terminal)) -> ByteString -> Either ProtocolError final
singleInference complete decode = decodeSingle (streamInference complete decode)

streamInference :: (part -> terminal -> final) -> (ByteString -> Either ProtocolError (part, Maybe terminal))
  -> ByteString -> Either ProtocolError (Record part final)
streamInference complete decode bytes = do
  (part, terminal) <- decode bytes
  pure (maybe (Progress part) (Terminal . complete part) terminal)

decodeSingle :: (ByteString -> Either ProtocolError (Record part final)) -> ByteString -> Either ProtocolError final
decodeSingle decode bytes = do
  record <- decode bytes
  case record of
    Progress _ -> Left IncompleteSingle
    Terminal final -> Right final

-- | Prepare embeddings for the selected input profile. The decoder checks
-- the vector count against the encoded inputs and requires nonempty vectors
-- of consistent width. An explicit local empty batch expects zero vectors.
prepareEmbed :: EmbedTarget -> EmbedRequest -> Either InputError (PreparedSingle (Reply Embeddings))
prepareEmbed target = prepareEmbedding target Nothing

-- | Select the runner for a configured-server embedding request. This uses
-- the local embedding profile, including media and load-only empty input.
prepareEmbedWithRunner :: NonEmptyText -> EmbedRequest -> Either InputError (PreparedSingle (Reply Embeddings))
prepareEmbedWithRunner runner = prepareEmbedding LocalEmbedExtensions (Just runner)

prepareEmbedding :: EmbedTarget -> Maybe NonEmptyText -> EmbedRequest
  -> Either InputError (PreparedSingle (Reply Embeddings))
prepareEmbedding target runner request = do
  (!count, inputEncoding) <- encodeEmbedInput target input
  let bytes = Encoding.encodingToLazyByteString $ Encoding.pairs $
        field "model" (modelText model)
        <> Encoding.pair "input" inputEncoding
        <> optional "truncate" (embedTruncate options)
        <> optional "dimensions" (embedDimensions options)
        <> foldMap keepAliveField (embedKeepAlive options)
        <> foldMap optionsField (embedModelOptions options)
        <> optional "runner" (nonEmptyTextValue <$> runner)
  pure (prepareJSON destination Embed.embedEndpoint bytes (RequiredBody (decodeEmbeddings count)))
  where
    (model, input, options) = embedRequestFields request
    destination = case target of
      PortableEmbed selected -> selected
      LocalEmbedExtensions -> ConfiguredServer

encodeEmbedInput :: EmbedTarget -> EmbedInput -> Either InputError (Int, Encoding.Encoding)
encodeEmbedInput _ (TextInput text) = Right $ case text of
  TextOne value -> (1, Aeson.toEncoding (nonEmptyTextValue value))
  TextBatch items -> (NonEmpty.length items, Aeson.toEncoding (NonEmpty.toList items))
encodeEmbedInput target@(PortableEmbed _) _ = Left (UnsupportedEmbedInput target)
encodeEmbedInput LocalEmbedExtensions (MediaOne item) = Right (1, encodeMediaItem item)
encodeEmbedInput LocalEmbedExtensions (MediaBatch items) =
  Right (NonEmpty.length items, Encoding.list encodeItem (NonEmpty.toList items))
  where
    encodeItem (EmbedText text) = Aeson.toEncoding text
    encodeItem (EmbedMedia media) = encodeMediaItem media
encodeEmbedInput LocalEmbedExtensions EmptyBatch = Right (0, Aeson.toEncoding ([] :: [Text]))

encodeMediaItem :: MediaItem -> Encoding.Encoding
encodeMediaItem item = Encoding.pairs $
  optional "text" text <> optional "image" (base64 <$> image) <> optional "audio" (base64 <$> audio)
  where
    (text, image, audio) = mediaItemFields item
    base64 = decodeUtf8 . Base64.encode

decodeEmbeddings :: Int -> ByteString -> Either ProtocolError (Reply Embeddings)
decodeEmbeddings expected bytes = case Reply.decodeReply fixedFields parseEmbeddings bytes of
  Left problem -> Left (MalformedResponse problem)
  Right (Left providerError) -> embeddingProviderError embeddingKeys bytes providerError
  Right (Right reply) -> reply <$ validateVectors expected (Reply.replyValue reply)
  where
    fixedFields = Reply.FixedFields embeddingKeys []

embeddingKeys :: [Key]
embeddingKeys = ["embeddings", "model", "total_duration", "load_duration", "prompt_eval_count"]

-- The existing Reply decoder recognizes error envelopes. Check for mixed
-- success fields on that path before presenting the error as a provider error.
embeddingProviderError :: [Key] -> ByteString -> Text -> Either ProtocolError a
embeddingProviderError successKeys bytes message =
  case decodeExact bytes >>= parseEither (withObject "embedding error" hasSuccessFields) of
    Left problem -> Left (MalformedResponse problem)
    Right () -> Left (ProviderError message)
  where
    hasSuccessFields fields
      | any (\key -> KeyMap.member key fields) successKeys = fail "Ollama error object contains embedding fields"
      | otherwise = pure ()

parseEmbeddings :: Object -> Parser Embeddings
parseEmbeddings fields = do
  items <- fields .: "embeddings"
  metrics <- EmbedMetrics <$> Reply.optional fields "model"
    <*> nonnegative "total_duration" <*> nonnegative "load_duration" <*> nonnegative "prompt_eval_count"
  let width = case items of
        [] -> Nothing
        first : _ -> Just (length first)
  pure (Embeddings items width metrics)
  where
    nonnegative key = traverse Reply.nonnegative =<< Reply.optional fields key

validateVectors :: Int -> Embeddings -> Either ProtocolError ()
validateVectors expected result
  | actual /= expected = Left (EmbeddingCardinality expected actual)
  | Just index <- firstEmpty 0 items = Left (EmptyEmbeddingVector index)
  | Just width <- vectorWidth result = checkWidths width 0 items
  | otherwise = Right ()
  where
    items = vectors result
    actual = length items
    firstEmpty _ [] = Nothing
    firstEmpty !index (item : rest)
      | null item = Just index
      | otherwise = firstEmpty (index + 1) rest
    checkWidths _ _ [] = Right ()
    checkWidths width !index (item : rest)
      | length item /= width = Left (InconsistentEmbeddingWidth index width (length item))
      | otherwise = checkWidths width (index + 1) rest

-- | Prepare one legacy prompt for the configured server. HTTP 200 carries
-- one vector under @embedding@. An empty vector is a valid reply.
prepareLegacyEmbeddings :: LegacyEmbeddingsRequest -> PreparedSingle (Reply LegacyEmbeddings)
prepareLegacyEmbeddings request =
  prepareJSON ConfiguredServer (postJSON "/api/embeddings") bytes (RequiredBody decodeLegacyEmbeddings)
  where
    bytes = Encoding.encodingToLazyByteString $ Encoding.pairs $
      field "model" (modelText (legacyEmbeddingsModel request))
      <> foldMap runnerField (legacyEmbeddingsRunner request)
      <> field "prompt" (legacyEmbeddingsPrompt request)
      <> foldMap keepAliveField (legacyEmbeddingsKeepAlive request)
      <> maybe (field "options" Null) optionsField (legacyEmbeddingsOptions request)
    runnerField runner
      | Text.null runner = mempty
      | otherwise = field "runner" runner

decodeLegacyEmbeddings :: ByteString -> Either ProtocolError (Reply LegacyEmbeddings)
decodeLegacyEmbeddings bytes = case Reply.decodeReply (Reply.FixedFields keys []) parse bytes of
  Left problem -> Left (MalformedResponse problem)
  Right (Left message) -> embeddingProviderError keys bytes message
  Right (Right reply) -> Right reply
  where
    keys = ["embedding"]
    parse _ = LegacyEmbeddings <$> either fail pure (legacyEmbeddingComponents bytes)

-- decodeReply has checked the object and its delimiters before calling this
-- projection. Keep the start of each number token because Scientific drops
-- the sign of a zero coefficient.
legacyEmbeddingComponents :: ByteString -> Either String [Double]
legacyEmbeddingComponents = findEmbedding . afterDelimiter
  where
    afterDelimiter = Char8.dropWhile jsonSpace . BS.drop 1 . Char8.dropWhile jsonSpace

    findEmbedding input = case bsToTokens input of
      TkText key afterKey
        | key == "embedding" -> array valueStart
        | otherwise -> findEmbedding . afterDelimiter =<< checkStructure (bsToTokens valueStart)
        where valueStart = afterDelimiter afterKey
      _ -> Left "expected embedding field"

    array input = case bsToTokens input of
      TkArrayOpen items -> components [] (afterDelimiter input) items
      _ -> Left "expected an embedding array"

    components acc !input items = case items of
      TkArrayEnd _ -> Right (reverse acc)
      TkItem (TkNumber number remaining)
        | isInfinite value -> Left "embedding component exceeds float64 range"
        | otherwise -> components (signedValue : acc) (nextComponent input) remaining
        where
          !value = toRealFloat $ case number of
            NumInteger integer -> fromInteger integer
            NumDecimal decimal -> decimal
            NumScientific decimal -> decimal
          !signedValue
            | value == 0 && "-" `BS.isPrefixOf` input = -0.0
            | otherwise = value
      _ -> Left "expected a numeric embedding component"

    nextComponent = afterDelimiter . Char8.dropWhile (\char -> char /= ',' && char /= ']')

prepareBlobHead :: BlobDigest -> PreparedSingle BlobPresence
prepareBlobHead digest =
  PreparedSingle (RequestHead ConfiguredServer blobCheckMethod (blobPath digest) "" Nothing)
    NoBody (fmap RequireEmpty <$> blobPresenceStatuses)

prepareBlobUpload :: BlobDigest -> PreparedUpload BlobUpload
prepareBlobUpload digest =
  PreparedUpload (RequestHead ConfiguredServer blobUploadMethod (blobPath digest) "" (Just blobContentType))
    digest (fmap RequireEmpty <$> blobUploadStatuses)

-- | Prepare @HEAD /@. HTTP 200 requires zero delivered body bytes.
prepareRootHead :: PreparedSingle ()
prepareRootHead = prepareReadinessHead "/"

-- | Prepare @GET /@. HTTP 200 requires the exact plain-text readiness message.
prepareRoot :: PreparedSingle ServerReadiness
prepareRoot = PreparedSingle (RequestHead ConfiguredServer "GET" "/" "" Nothing)
  NoBody [(200, RequiredBody decodeRoot)]
  where
    decodeRoot bytes
      | bytes == "Ollama is running" = Right (ServerReadiness (decodeUtf8 bytes))
      | otherwise = Left (MalformedResponse "expected Ollama is running")

-- | Prepare @HEAD /api/version@. HTTP 200 requires zero delivered body bytes.
prepareVersionHead :: PreparedSingle ()
prepareVersionHead = prepareReadinessHead (endpointPath Native.versionEndpoint)

-- | Prepare @HEAD /api/tags@ on the configured server. HTTP 200 requires
-- zero delivered body bytes.
prepareTagsHead :: PreparedSingle ()
prepareTagsHead = prepareReadinessHead (endpointPath Models.modelsEndpoint)

prepareReadinessHead :: ByteString -> PreparedSingle ()
prepareReadinessHead path = PreparedSingle (RequestHead ConfiguredServer "HEAD" path "" Nothing)
  NoBody [(200, RequireEmpty ())]

-- | Prepare @GET /api/status@ on the configured server. HTTP 200 requires
-- a JSON response with the cloud setting and its source.
prepareStatus :: PreparedSingle (Reply ServerStatus)
prepareStatus = prepareGet ConfiguredServer (getJSON "/api/status") "" (providerResult decodeStatus)
  where
    decodeStatus = Reply.decodeReply fields $ \body ->
      ServerStatus <$> (body .: "cloud" >>= withObject "cloud status" parseCloud)
    parseCloud cloud = CloudStatus <$> cloud .: "disabled" <*> cloud .: "source"
    fields = Reply.FixedFields [] [("cloud", Reply.FixedFields ["disabled", "source"] [])]

prepareTags :: Destination -> PreparedSingle (Reply [AvailableModel])
prepareTags destination = prepareGet destination Models.modelsEndpoint "" (providerResult Models.decodeModels)

prepareShow :: ShowInput -> PreparedSingle (Reply ShowResult)
prepareShow input = prepareJSON ConfiguredServer Models.showEndpoint (encodeShowInput input)
  (RequiredBody (providerResult (decodeShowResult input)))

-- | Prepare the inventory request with a best-effort projection of each
-- model's metadata. A JSON body is required for statuses 200 through 299.
prepareTagsDiscovery :: Destination -> PreparedSingle (Reply [TagDiscovery])
prepareTagsDiscovery destination =
  discoverySingle (endpointHead destination Models.modelsEndpoint "" Nothing) NoBody decodeTagsDiscovery

-- | Prepare Show with a discovery projection of model details, capabilities,
-- thinking modes and remote markers. A JSON body is required for statuses
-- 200 through 299.
prepareShowDiscovery :: ShowInput -> PreparedSingle (Reply ShowDiscoveryResult)
prepareShowDiscovery input =
  discoverySingle request (JSONBytes (encodeShowInput input)) (decodeShowDiscovery input)
  where
    endpoint = Models.showEndpoint
    request = endpointHead ConfiguredServer endpoint "" (Just (endpointContentType endpoint))

discoverySingle :: RequestHead -> BodyBytes -> Reply.ReplyDecoder a -> PreparedSingle (Reply a)
discoverySingle request bytes decode =
  PreparedSingle request bytes [(status, body) | status <- [200..299]]
  where
    body = RequiredBody (providerResult decode)

preparePS :: PreparedSingle (Reply [RunningModel])
preparePS = prepareGet ConfiguredServer Models.runningEndpoint "" (providerResult Models.decodeRunning)

-- | Catalogue with the extra manifest details and advertised capabilities.
prepareNativeTags :: Destination -> PreparedSingle (Reply [NativeTag])
prepareNativeTags destination =
  prepareGet destination Models.modelsEndpoint "" (providerResult decodeNativeTags)

-- | Running models with the runner reported for each row.
prepareNativePS :: PreparedSingle (Reply [NativeRunningModel])
prepareNativePS =
  prepareGet ConfiguredServer Models.runningEndpoint "" (providerResult decodeNativePS)

prepareVersion :: PreparedSingle (Reply ServerVersion)
prepareVersion = prepareGet ConfiguredServer Native.versionEndpoint "" (providerResult Native.decodeVersion)

prepareCreate :: Model -> CreateConfig -> PreparedSingle (Reply Progress)
prepareCreate model config =
  lifecycleSingle Native.createEndpoint (Native.encodeCreate model (Just False) config)

prepareCreateStream :: Model -> CreateConfig -> PreparedStream (Reply Progress) (Reply Progress)
prepareCreateStream model config =
  lifecycleStream Native.createEndpoint (Native.encodeCreate model (Just True) config)

preparePull :: PullInput -> PreparedSingle (Reply Progress)
preparePull input = lifecycleSingle (Native.transferEndpoint Native.Pull) (encodePull False input)

preparePullStream :: PullInput -> PreparedStream (Reply Progress) (Reply Progress)
preparePullStream input = lifecycleStream (Native.transferEndpoint Native.Pull) (encodePull True input)

encodePull :: Bool -> PullInput -> LBS.ByteString
encodePull streaming (PullInput model runner insecure) = case runner of
  Nothing -> Native.encodeTransfer model (Just streaming) insecure
  Just value -> Encoding.encodingToLazyByteString $ Encoding.pairs $
    optional "insecure" (if insecure then Just True else Nothing)
      <> field "model" (modelText model) <> field "runner" (nonEmptyTextValue value) <> field "stream" streaming

preparePush :: PushInput -> PreparedSingle (Reply Progress)
preparePush (PushInput model insecure) =
  lifecycleSingle (Native.transferEndpoint Native.Push) (Native.encodeTransfer model (Just False) insecure)

preparePushStream :: PushInput -> PreparedStream (Reply Progress) (Reply Progress)
preparePushStream (PushInput model insecure) =
  lifecycleStream (Native.transferEndpoint Native.Push) (Native.encodeTransfer model (Just True) insecure)

lifecycleSingle :: JSONEndpoint -> LBS.ByteString -> PreparedSingle (Reply Progress)
lifecycleSingle endpoint bytes =
  prepareJSON ConfiguredServer endpoint bytes (RequiredBody (decodeSingle decodeLifecycle))

lifecycleStream :: JSONEndpoint -> LBS.ByteString -> PreparedStream (Reply Progress) (Reply Progress)
lifecycleStream endpoint bytes = prepareJSONStream ConfiguredServer endpoint bytes decodeLifecycle

decodeLifecycle :: ByteString -> Either ProtocolError (Record (Reply Progress) (Reply Progress))
decodeLifecycle raw = do
  reply <- providerResult Native.decodeProgress raw
  pure (if Native.completeProgress (Reply.replyValue reply) then Terminal reply else Progress reply)

prepareCopy :: CopyRequest -> PreparedSingle (Maybe (Reply CopyStatus))
prepareCopy request = prepareJSON ConfiguredServer Native.copyEndpoint (Native.encodeCopy request)
  (OptionalBody Nothing (providerResult Native.decodeCopy))

prepareDelete :: DeleteRequest -> PreparedSingle ()
prepareDelete request = PreparedSingle
  (RequestHead ConfiguredServer Delete.deleteMethod Delete.deletePath "" (Just Delete.deleteContentType))
  (JSONBytes (Delete.encodeDeleteRequest request)) [(Delete.deleteSuccessStatus, RequireEmpty ())]

prepareSystemOne :: Destination -> SystemOneRequest -> PreparedSingle SystemOneResponse
prepareSystemOne destination request = prepareJSON destination SystemOne.systemOneEndpoint
  (SystemOne.encodeSystemOneRequest request) (RequiredBody (providerResult (SystemOne.decodeSystemOneResponse request)))

-- | Prepared decision request for the configured server with optional runner
-- selection, native JSON state and questions, typed answers and cached prompt metrics.
prepareNativeSystemOne :: Maybe NonEmptyText -> NativeSystemOneRequest
  -> PreparedSingle (Reply NativeSystemOneReply)
prepareNativeSystemOne runner request = prepareJSON ConfiguredServer SystemOne.systemOneEndpoint
  (encodeNativeSystemOne (nonEmptyTextValue <$> runner) request)
  (RequiredBody (providerResult (decodeNativeSystemOne request)))

prepareUsage :: Destination -> UsageQuery -> PreparedSingle (Reply Usage)
prepareUsage destination query = prepareGet destination Account.usageEndpoint encodedQuery
  (providerResult (decodePreparedUsage query))
  where
    -- The legacy encoder always includes '?'. The executor view excludes it.
    encodedQuery = BS.drop 1 (Account.encodeUsageQuery query)

decodePreparedUsage :: UsageQuery -> Reply.ReplyDecoder Usage
decodePreparedUsage query bytes = do
  decoded <- case Account.decodeUsage query bytes of
    Left problem -> retryWithOmittedNulls problem
    result -> result
  traverse validateCounts decoded
  where
    validateCounts reply =
      let usage = Reply.replyValue reply
          summaries = Account.usageTotals usage : [summary | Account.UsageBucket _ _ _ summary <- Account.usageBuckets usage]
      in if all validSummary summaries then Right reply else Left "usage token counts must be nonnegative"
    validSummary (Account.UsageSummary metrics groups remainder) =
      validCounts metrics && all (all (validCounts . snd)) groups && all validCounts remainder
    validCounts (Account.UsageMetrics _ _ input cached output) = all (all (>= 0)) [input, cached, output]

    -- The frozen account decoder requires optional metrics to be omitted.
    -- Retry with only null metric members removed, and retain the original
    -- bytes and document in the prepared Reply.
    retryWithOmittedNulls problem = do
      _ <- decodeExact bytes
      normalized <- omitNullUsageMetrics bytes
      if normalized == bytes then Left problem else do
        decoded <- Account.decodeUsage query normalized
        case decoded of
          Left message -> pure (Left message)
          Right reply -> Reply.decodeReply (Reply.replyFields reply) (\_ -> pure (Reply.replyValue reply)) bytes

-- Rewrite containers in a checked usage document while copying retained
-- values verbatim so the retry has the same numeric syntax and limits.
omitNullUsageMetrics :: ByteString -> Either String ByteString
omitNullUsageMetrics bytes =
  LBS.toStrict . Encoding.encodingToLazyByteString . Encoding.unsafeToEncoding
    <$> editObject usage (skipSpace bytes)
  where
    usage "totals" = fmap Just . editObject summary
    usage "buckets" = fmap Just . editArray (editObject summary)
    usage _ = retain
    summary "groups" = fmap Just . editArray (editObject metric)
    summary "remainder" = fmap Just . editObject metric
    summary key = metric key
    metric key raw
      | key `elem` ["usage_usd", "input_tokens", "cached_input_tokens", "output_tokens"]
      , Char8.dropWhileEnd jsonSpace raw == "null" = pure Nothing
      | otherwise = retain raw
    retain = pure . Just . Builder.byteString

    editObject edit raw = case bsToTokens raw of
      TkRecordOpen _ -> surround "{" "}" '}' (member edit) raw
      _ -> pure (Builder.byteString raw)
    editArray edit raw = case bsToTokens raw of
      TkArrayOpen _ -> surround "[" "]" ']' (item edit) raw
      _ -> pure (Builder.byteString raw)
    member edit input = case bsToTokens input of
      TkText key afterKey -> do
        let start = skipSpace (BS.drop 1 (skipSpace afterKey))
        (raw, rest) <- valueBytes start
        replacement <- edit key raw
        pure ((Builder.byteString (prefix input start) <>) <$> replacement, rest)
      _ -> Left "expected a usage object member"
    item edit input = do
      (raw, rest) <- valueBytes input
      result <- edit raw
      pure (Just result, rest)
    surround open close delimiter readItem raw =
      (\items -> open <> commaSeparated items <> close) <$> collect [] (skipSpace (BS.drop 1 raw))
      where
        collect items input = case Char8.uncons input of
          Just (end, _) | end == delimiter -> Right (reverse items)
          _ -> do
            (result, rest) <- readItem input
            let nextItems = maybe items (: items) result
            case Char8.uncons (skipSpace rest) of
              Just (',', next) -> collect nextItems (skipSpace next)
              Just (end, _) | end == delimiter -> Right (reverse nextItems)
              _ -> Left "expected a usage container delimiter"
    commaSeparated [] = mempty
    commaSeparated (first : rest) = first <> foldMap ("," <>) rest
    valueBytes start = do
      rest <- checkStructure (bsToTokens start)
      pure (prefix start rest, rest)
    prefix start suffix = BS.take (BS.length start - BS.length suffix) start
    skipSpace = Char8.dropWhile jsonSpace

prepareBalance :: Destination -> PreparedSingle (Reply Balance)
prepareBalance destination =
  prepareGet destination Account.balanceEndpoint "" (providerResult Account.decodeBalance)

prepareWebSearch :: SearchRequest -> PreparedSingle (Reply [SearchResult])
prepareWebSearch request = prepareJSON OllamaCloud Web.searchEndpoint (Web.encodeSearch request)
  (RequiredBody (providerResult Web.decodeSearch))

prepareWebFetch :: FetchRequest -> PreparedSingle (Reply FetchResult)
prepareWebFetch request = prepareJSON OllamaCloud Web.fetchEndpoint (Web.encodeFetch request)
  (RequiredBody (providerResult Web.decodeFetch))

mePath, signoutPath, keyPathPrefix :: ByteString
mePath = "/api/me"
signoutPath = "/api/signout"
keyPathPrefix = "/api/user/keys/"

-- | Look up the configured server's signed-in account. The request has no body.
prepareMe :: PreparedSingle (Reply UserResponse)
prepareMe = localSingle "POST" mePath NoBody (localResult decodeUser) [401, 500, 503]
  where
    decodeUser = Reply.decodeReply (Reply.FixedFields keys []) $ \fields -> do
      accountId <- fields .: "id"
      name <- fields .: "name"
      plan <- fields .: "plan"
      let parts = Text.splitOn "-" accountId
          uuid = map Text.length parts == [8, 4, 4, 4, 12] && all (Text.all isHexDigit) parts
      if uuid && not (Text.null name || Text.null (Text.strip plan))
        then UserResponse accountId <$> fields .: "email" <*> pure name
          <*> Reply.optional fields "bio" <*> Reply.optional fields "avatarurl"
          <*> Reply.optional fields "firstname" <*> Reply.optional fields "lastname" <*> pure plan
        else fail "invalid account identity"
    keys = ["id", "email", "name", "bio", "avatarurl", "firstname", "lastname", "plan"]

-- | Prepare local signout. The pinned server returns HTTP 200 with JSON null.
prepareSignout :: PreparedSingle ()
prepareSignout = prepareSession "POST" signoutPath

-- | Prepare the deprecated DELETE alias for local signout. The server
-- ignores this path segment and signs out its own account. The caller supplies
-- the segment in unpadded base64url spelling and it is used verbatim.
prepareDisconnect :: Text -> Either EncodedKeyError (PreparedSingle ())
prepareDisconnect key
  | Text.null key || not (Text.all base64url key) = Left InvalidEncodedKey
  | otherwise = Right (prepareSession "DELETE" (keyPathPrefix <> encodeUtf8 key))
  where
    base64url c = ('A' <= c && c <= 'Z') || ('a' <= c && c <= 'z') || ('0' <= c && c <= '9')
      || c == '-' || c == '_'

prepareSession :: ByteString -> ByteString -> PreparedSingle ()
prepareSession method path = localSingle method path NoBody decodeSession [401, 500]
  where
    decodeSession bytes = case decodeExact bytes of
      Right Null -> Right ()
      document -> localErrorEnvelope document

webSearchExperimentalEndpoint, webFetchExperimentalEndpoint :: JSONEndpoint
webSearchExperimentalEndpoint = postJSON "/api/experimental/web_search"
webFetchExperimentalEndpoint = postJSON "/api/experimental/web_fetch"

-- | Search via the configured server's signed-in account. The JSON payload
-- uses the same codec as 'prepareWebSearch'.
prepareWebSearchExperimental :: SearchRequest -> PreparedSingle (Reply [SearchResult])
prepareWebSearchExperimental request = prepareExperimentalWeb webSearchExperimentalEndpoint
  (Web.encodeSearch request) Web.decodeSearch

-- | Fetch via the configured server's signed-in account. The JSON payload
-- uses the same codec as 'prepareWebFetch'.
prepareWebFetchExperimental :: FetchRequest -> PreparedSingle (Reply FetchResult)
prepareWebFetchExperimental request = prepareExperimentalWeb webFetchExperimentalEndpoint
  (Web.encodeFetch request) Web.decodeFetch

prepareExperimentalWeb :: JSONEndpoint -> LBS.ByteString -> Reply.ReplyDecoder a -> PreparedSingle (Reply a)
prepareExperimentalWeb endpoint body decode =
  localSingle (endpointMethod endpoint) (endpointPath endpoint) (JSONBytes body)
    (localResult decode) [400, 401, 403, 429, 500, 502]

-- | Read the configured server's cached or default recommendations. The
-- local handler sends an ordered list under @recommendations@.
prepareModelRecommendations :: PreparedSingle (Reply ModelRecommendations)
prepareModelRecommendations = prepareGet ConfiguredServer (getJSON "/api/experimental/model-recommendations")
  "" (localResult decodeRecommendations)
  where
    decodeRecommendations = Reply.decodeReply fields $ \body ->
      ModelRecommendations <$> (traverse parseRecommendation =<< body .: "recommendations")
    parseRecommendation = withObject "model recommendation" $ \entry ->
      ModelRecommendation <$> entry .: "model" <*> entry .: "description"
        <*> estimate entry "context_length" <*> estimate entry "max_output_tokens"
        <*> estimate entry "vram_bytes" <*> Reply.optional entry "required_plan"
        <*> pure (KeyMap.lookup "thinking" entry >>= parseMaybe (withObject "recommendation thinking" parseThinking))
    estimate entry key = traverse Reply.nonnegative =<< entry .:? key
    parseThinking entry = RecommendationThinking <$> entry .: "values" <*> entry .: "default"
    fields = Reply.FixedFields [] [("recommendations", Reply.FixedFields
      ["model", "description", "context_length", "max_output_tokens", "vram_bytes", "required_plan"]
      [("thinking", Reply.FixedFields ["values", "default"] [])])]

localSingle :: ByteString -> ByteString -> BodyBytes -> (ByteString -> Either ProtocolError a)
  -> [Int] -> PreparedSingle a
localSingle method path body decode failures =
  PreparedSingle (RequestHead ConfiguredServer method path "" contentType) body
    ((200, RequiredBody decode) : map (\status -> (status, errorBody)) failures)
  where
    contentType = case body of
      NoBody -> Nothing
      JSONBytes _ -> Just "application/json"
    errorBody = RequiredBody (localErrorEnvelope . decodeExact)

localResult :: Reply.ReplyDecoder a -> ByteString -> Either ProtocolError (Reply a)
localResult decode bytes = case decode bytes of
  Left _ -> malformedLocalResponse
  Right (Left _) -> redactedLocalError
  Right (Right reply) -> Right reply

localErrorEnvelope :: Either String Value -> Either ProtocolError a
localErrorEnvelope document = case document of
  Right (Object fields) | Just (String _) <- KeyMap.lookup "error" fields -> redactedLocalError
  _ -> malformedLocalResponse

redactedLocalError :: Either ProtocolError a
redactedLocalError = Left (ProviderError "local Ollama returned an error")

-- A JSON diagnostic can quote wire keys, even when the response is malformed.
malformedLocalResponse :: Either ProtocolError a
malformedLocalResponse = Left (MalformedResponse "invalid local Ollama response")

prepareGet :: Destination -> JSONEndpoint -> ByteString
  -> (ByteString -> Either ProtocolError a) -> PreparedSingle a
prepareGet destination endpoint query decode =
  PreparedSingle (endpointHead destination endpoint query Nothing) NoBody
    [(endpointSuccessStatus endpoint, RequiredBody decode)]

prepareJSON :: Destination -> JSONEndpoint -> LBS.ByteString -> SingleBody a -> PreparedSingle a
prepareJSON destination endpoint bytes decode =
  PreparedSingle (endpointHead destination endpoint "" (Just (endpointContentType endpoint)))
    (JSONBytes bytes) [(endpointSuccessStatus endpoint, decode)]

prepareJSONStream :: Destination -> JSONEndpoint -> LBS.ByteString
  -> (ByteString -> Either ProtocolError (Record part final)) -> PreparedStream part final
prepareJSONStream destination endpoint bytes =
  PreparedStream (endpointHead destination endpoint "" (Just (endpointContentType endpoint)))
    (JSONBytes bytes) (endpointSuccessStatus endpoint)

endpointHead :: Destination -> JSONEndpoint -> ByteString -> Maybe ByteString -> RequestHead
endpointHead destination endpoint = RequestHead destination (endpointMethod endpoint) (endpointPath endpoint)

providerResult :: (ByteString -> Either String (Either Text a)) -> ByteString -> Either ProtocolError a
providerResult decode bytes = case decode bytes of
  Left problem -> Left (MalformedResponse problem)
  Right (Left message) -> Left (ProviderError message)
  Right (Right result) -> Right result

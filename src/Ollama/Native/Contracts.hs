{-# LANGUAGE NoImplicitPrelude #-}
{-# LANGUAGE OverloadedStrings #-}

-- | Typed inputs and replies for the native Ollama protocol. Start with smart
-- constructors such as 'mkModel', 'mediaItem' and 'embedInput', then prepare
-- the request with "Ollama.Native.Operations". The application owns transport
-- and model capability selection.
module Ollama.Native.Contracts
  ( Model, mkModel, modelText
  , BlobDigest, parseBlobDigest, blobDigestText, BlobPresence (..), BlobUpload (..)
  , CheckedObject, validateObject
  , Reply, replyBytes, replyValue, replyDocument, replyFields
  , RequestFormat (..), KeepAlive (..), Logprobs (..), Logprob (..), TokenProbability (..)
  , Destination (..), InputError (..), ProtocolError (..), UnexpectedStatus (..), NativeError (..)
  , NonEmptyText, nonEmptyText, nonEmptyTextValue, ThinkSetting (..)
  , Message (..), Role (..), ToolDefinition (..), NativeToolDefinition (..), NativeToolFunction (..)
  , ToolCall (..), ToolResultRef (..)
  , userMessage
  , InferenceOptions (..), defaultInferenceOptions
  , InferenceControls (..), defaultInferenceControls, InferenceReply (..)
  , ChatOptions (..), defaultChatOptions, ChatInput, chatInput, chatInputFields
  , GenerateOptions (..), defaultGenerateOptions, GenerateInput, generateInput, generateInputFields
  , ChatPart (..), ChatFinal (..), GeneratePart (..), GenerateFinal (..), NativeGenerateFinal (..), Metrics (..)
  , TextInputs (..), EmbedInput (..), EmbedItem (..), EmbedTarget (..)
  , MediaItem, mediaItem, mediaItemFields
  , EmbedOptions (..), defaultEmbedOptions, EmbedRequest, embedInput, embedRequestFields
  , Embeddings (..), EmbedMetrics (..)
  , LegacyEmbeddingsRequest (..), LegacyEmbeddings (..)
  , AvailableModel (..), RunningModel (..), ModelDetails (..), ServerVersion (..)
  , NativeTag (..), NativeRunningModel (..)
  , ServerReadiness (..), ServerStatus (..), CloudStatus (..)
  , ShowInput (..), ShowSelection (..), defaultShowInput
  , ShowResult (..), ShowDescription (..), ShowDetails (..), ShowManifest (..)
  , ShowManifestsResult (..), ShowManifestDescription (..)
  , DiscoveryField (..), TagDiscovery (..)
  , ShowDiscoveryResult (..), ShowDiscoveryDescription (..), ShowDiscoveryManifest (..)
  , DiscoveryThinking (..), ThinkingMode (..)
  , CreateConfig, parseCreateConfig, PullInput (..), PushInput (..)
  , Progress, progressStatus, progressDigest, progressTotal, progressCompleted
  , CopyRequest (..), CopyStatus (..), DeleteRequest, mkDeleteRequest
  , SystemOneRequest, mkSystemOneRequest, SystemOneResponse (..), Answer (..)
  , NativeSystemOneRequest, NativeSystemOneReply (..), NativeSystemOneAnswer (..)
  , nativeSystemOneRequest, nativeSystemOneFromRequest
  , Questions, Question (..), parseQuestions, questionDefinitions, State, mkState, parseStateJSON
  , Media, encodeMedia, SystemOneKeepAlive, parseKeepAlive
  , UsageQuery (..), UsageRange (..), UsageScope (..), Usage (..)
  , UsageMetrics (..), UsageSummary (..), UsageBucket (..)
  , Balance (..), Included (..), Period (..), LegacyLimit (..)
  , EncodedKeyError (..)
  , UserResponse (..), ModelRecommendations (..), ModelRecommendation (..), RecommendationThinking (..)
  , SearchRequest, SearchResult (..), FetchRequest, FetchResult (..), mkSearchRequest, mkFetchRequest
  , RequestIdentity (..)
  ) where

import Data.Aeson (Value)
import Data.ByteString (ByteString)
import qualified Data.ByteString as BS (null)
import Data.Int (Int64)
import Data.List.NonEmpty (NonEmpty)
import Data.Scientific (Scientific)
import Data.Text (Text)
import qualified Data.Text as Text (null)
import Ollama.Account
  ( Balance (..), Included (..), LegacyLimit (..), Period (..), Usage (..), UsageBucket (..)
  , UsageMetrics (..), UsageQuery (..), UsageRange (..), UsageScope (..), UsageSummary (..)
  )
import Ollama.BlobDigest (BlobDigest, BlobPresence (..), BlobUpload (..), blobDigestText, parseBlobDigest)
import Ollama.Delete (DeleteRequest, mkDeleteRequest)
import Ollama.GenerationFields (KeepAlive (..), Logprob (..), Logprobs (..), RequestFormat (..), TokenProbability (..))
import Ollama.Internal.NativeDecision
  ( NativeSystemOneRequest, NativeSystemOneReply (..), NativeSystemOneAnswer (..)
  , nativeSystemOneRequest, nativeSystemOneFromRequest
  )
import Ollama.Internal.NativeModels
  ( DiscoveryField (..), DiscoveryThinking (..), NativeRunningModel (..), NativeTag (..)
  , ShowDescription (..), ShowDetails (..), ShowInput (..), ShowManifest (..), ShowManifestDescription (..)
  , ShowDiscoveryDescription (..), ShowDiscoveryManifest (..), ShowDiscoveryResult (..)
  , ShowManifestsResult (..), ShowResult (..), ShowSelection (..), TagDiscovery (..), ThinkingMode (..)
  , defaultShowInput
  )
import Ollama.JSON (CheckedObject, validateObject)
import Ollama.Model (Model, mkModel, modelText)
import Ollama.Models (AvailableModel (..), ModelDetails (..), RunningModel (..))
import Ollama.Native
  ( CopyRequest (..), CopyStatus (..), CreateConfig, ServerVersion (..)
  , Progress (progressStatus, progressDigest, progressTotal, progressCompleted), parseCreateConfig
  )
import Ollama.Reply (Reply, replyBytes, replyDocument, replyFields, replyValue)
import Ollama.SystemOne
  ( Answer (..), Media, Question (..), Questions, State, SystemOneKeepAlive, SystemOneRequest, SystemOneResponse (..)
  , encodeMedia, mkState, mkSystemOneRequest, parseKeepAlive, parseQuestions, parseStateJSON, questionDefinitions
  )
import Ollama.Web (FetchRequest, FetchResult (..), SearchRequest, SearchResult (..), mkFetchRequest, mkSearchRequest)
import Prelude
  ( Bool, Double, Either (Left, Right), Eq, Int, Maybe (Just, Nothing), Show, String
  , not, otherwise, (<=)
  )

-- | Selects the origin profile. The caller supplies the configured server
-- origin or resolves the direct Ollama Cloud destination.
data Destination = ConfiguredServer | OllamaCloud
  deriving (Eq, Show)

-- | Identity expected by a prepared route. This metadata carries no credential material.
data RequestIdentity
  = ConfiguredByExecutor
    -- ^ Use the application's connection policy for its configured server.
  | SignedInServerAccount
    -- ^ The configured server uses its signed-in account for the upstream request.
  | DirectCloudBearer
    -- ^ The caller supplies a bearer credential for direct cloud access.
  | PublicCloudCatalog
    -- ^ The direct cloud catalog is public.
  deriving (Eq, Show)

-- | Plain-text readiness message returned by the configured server's root GET.
newtype ServerReadiness = ServerReadiness { readinessText :: Text }
  deriving (Eq, Show)

-- | Status reported by the configured server.
newtype ServerStatus = ServerStatus { serverCloudStatus :: CloudStatus }
  deriving (Eq, Show)

-- | The configured server's cloud setting and its provider-supplied source.
data CloudStatus = CloudStatus
  { cloudDisabled :: Bool
  , cloudSource :: Text
  }
  deriving (Eq, Show)

-- | Account reported by @POST /api/me@. The pinned server supplies @free@
-- when the upstream account has no plan. The ID is UUID text.
data UserResponse = UserResponse
  { userId :: Text
  , userEmail :: Text
  , userName :: Text
  , userBio :: Maybe Text
  , userAvatarUrl :: Maybe Text
  , userFirstName :: Maybe Text
  , userLastName :: Maybe Text
  , userPlan :: Text
  }
  deriving (Eq, Show)

-- | Ordered recommendations served from the configured server's defaults or cache.
newtype ModelRecommendations = ModelRecommendations { recommendations :: [ModelRecommendation] }
  deriving (Eq, Show)

-- | One recommendation with optional resource, access and thinking metadata.
data ModelRecommendation = ModelRecommendation
  { recommendedModel :: Text
  , recommendationDescription :: Text
  , recommendationContextLength :: Maybe Int64
  , recommendationMaxOutputTokens :: Maybe Int64
  , recommendationVRAMBytes :: Maybe Int64
  , recommendationRequiredPlan :: Maybe Text
    -- | 'Nothing' when the descriptor is absent or contains unsupported metadata.
  , recommendationThinking :: Maybe RecommendationThinking
  }
  deriving (Eq, Show)

-- | Advertised boolean and named thinking choices. The cache can carry
-- null members when upstream metadata is incomplete.
data RecommendationThinking = RecommendationThinking
  { recommendationThinkingValues :: Maybe [ThinkingMode]
  , recommendationThinkingDefault :: Maybe ThinkingMode
  }
  deriving (Eq, Show)

data PullInput = PullInput
  { pullModel :: Model
  , pullRunner :: Maybe NonEmptyText
  , pullInsecure :: Bool
  }

data PushInput = PushInput
  { pushModel :: Model
  , pushInsecure :: Bool
  }

-- | Validation failures while constructing or preparing an input.
data InputError
  = EmptyMediaItem
  | NonPositiveDimensions Int64
  | UnsupportedEmbedInput EmbedTarget
  deriving (Eq, Show)

-- | Expected a nonempty path segment using the unpadded base64url alphabet.
data EncodedKeyError = InvalidEncodedKey
  deriving (Eq, Show)

-- | Body-rule, provider and decoding failures after status selection.
data ProtocolError
  = MalformedResponse String
  | ProviderError Text
  | MissingBody
  | UnexpectedBody
  | IncompleteSingle
  | EmbeddingCardinality Int Int -- Expected and actual count
  | EmptyEmbeddingVector Int -- Zero-based vector index
  | InconsistentEmbeddingWidth Int Int Int -- Zero-based index, expected and actual width
  deriving (Eq, Show)

-- | The actual status code when a prepared operation has no rule for it.
newtype UnexpectedStatus = UnexpectedStatus { statusCode :: Int }
  deriving (Eq, Show)

-- | Native Ollama error envelope. The status code and text are present in
-- the remote-model @StatusError@ form. The transport status is separate.
data NativeError = NativeError
  { nativeErrorMessage :: Text
  , nativeErrorStatus :: Maybe Int
  , nativeErrorStatusText :: Maybe Text
  , nativeErrorSigninUrl :: Maybe Text
  }
  deriving (Eq, Show)

newtype NonEmptyText = NonEmptyText Text
  deriving (Eq, Show)

nonEmptyText :: Text -> Maybe NonEmptyText
nonEmptyText value
  | Text.null value = Nothing
  | otherwise = Just (NonEmptyText value)

nonEmptyTextValue :: NonEmptyText -> Text
nonEmptyTextValue (NonEmptyText value) = value

data ThinkSetting = UseModelDefault | ThinkEnabled Bool | ThinkAt NonEmptyText
  deriving (Eq, Show)

data Role = System | User | Assistant | Tool | OtherRole Text
  deriving (Eq, Show)

data ToolDefinition = ToolDefinition
  { toolName :: NonEmptyText
  , toolDescription :: Maybe Text
  , toolParameters :: CheckedObject
  }

-- | A tool declaration for configured-server Chat. Model templates can read
-- the outer type and any JSON value in @items@. 'Nothing' omits the
-- corresponding member, including @function@ for a template-only tool.
data NativeToolDefinition = NativeToolDefinition
  { nativeToolType :: Text
  , nativeToolItems :: Maybe Value
  , nativeToolFunction :: Maybe NativeToolFunction
  }

-- | An optional @function@ object for a native Chat tool. 'Nothing' omits
-- a member. An explicitly empty name is sent as @"name":""@. The pinned
-- server exposes an empty name to Go chat templates in either case.
data NativeToolFunction = NativeToolFunction
  { nativeToolFunctionName :: Maybe Text
  , nativeToolFunctionDescription :: Maybe Text
  , nativeToolFunctionParameters :: Maybe CheckedObject
  }

data ToolCall = ToolCall
  { toolCallId :: Maybe Text
  , toolCallIndex :: Maybe Int
  , toolCallName :: Text
  -- Keep the checked object so its member order and number spelling survive
  -- when a response call is included in a later message.
  , toolCallArguments :: CheckedObject
  }

data ToolResultRef = ToolResultRef
  { resultToolName :: Maybe Text
  , resultToolCallId :: Maybe Text
  }
  deriving (Eq, Show)

data Message = Message
  { messageRole :: Role
  , messageContent :: Text
  , messageThinking :: Maybe Text
  , messageImages :: [ByteString]
  , messageToolCalls :: [ToolCall]
  , messageToolResult :: Maybe ToolResultRef
  }

userMessage :: Text -> Message
userMessage content = Message User content Nothing [] [] Nothing

data InferenceOptions = InferenceOptions
  { inferenceThinking :: Maybe ThinkSetting
  , inferenceFormat :: Maybe RequestFormat
  , inferenceKeepAlive :: Maybe KeepAlive
  , inferenceModelOptions :: Maybe CheckedObject
  , inferenceLogprobs :: Maybe Logprobs
  }

defaultInferenceOptions :: InferenceOptions
defaultInferenceOptions = InferenceOptions Nothing Nothing Nothing Nothing Nothing

-- | Opt-in top-level controls for inference on the configured server. A
-- missing boolean uses the server default. Runner selection depends on the
-- model's manifests and is cleared by the pinned cloud forwarding branches.
data InferenceControls = InferenceControls
  { inferenceRunner :: Maybe NonEmptyText
  , inferenceTruncate :: Maybe Bool
  , inferenceShift :: Maybe Bool
  }
  deriving (Eq, Show)

defaultInferenceControls :: InferenceControls
defaultInferenceControls = InferenceControls Nothing Nothing Nothing

-- | One inference result with the wire identity and timestamp of that record.
data InferenceReply a = InferenceReply
  { inferenceReplyValue :: a
  , inferenceReplyModel :: Maybe Text
  , inferenceReplyCreatedAt :: Maybe Text
  , inferenceRemoteModel :: Maybe Text
  , inferenceRemoteHost :: Maybe Text
  }

data ChatOptions = ChatOptions
  { chatInferenceOptions :: InferenceOptions
  , chatTools :: [ToolDefinition]
  }

defaultChatOptions :: ChatOptions
defaultChatOptions = ChatOptions defaultInferenceOptions []

data ChatInput = ChatInput Model [Message] ChatOptions

-- | Construct an input from a model, ordered messages and options. Preparation
-- selects single or streamed output.
chatInput :: Model -> [Message] -> ChatOptions -> ChatInput
chatInput = ChatInput

chatInputFields :: ChatInput -> (Model, [Message], ChatOptions)
chatInputFields (ChatInput model messages options) = (model, messages, options)

data GenerateOptions = GenerateOptions
  { generateInferenceOptions :: InferenceOptions
  , generateSuffix :: Maybe Text
  , generateRaw :: Maybe Bool
  , generateImages :: [ByteString]
  }

defaultGenerateOptions :: GenerateOptions
defaultGenerateOptions = GenerateOptions defaultInferenceOptions Nothing Nothing []

data GenerateInput = GenerateInput Model Text Text GenerateOptions

-- | Construct an input from a model, prompt, system text and options.
-- Preparation selects single or streamed output.
generateInput :: Model -> Text -> Text -> GenerateOptions -> GenerateInput
generateInput = GenerateInput

generateInputFields :: GenerateInput -> (Model, Text, Text, GenerateOptions)
generateInputFields (GenerateInput model prompt system options) = (model, prompt, system, options)

data ChatPart = ChatPart
  { chatRole :: Role
  , chatContent :: Text
  , chatThinking :: Maybe Text
  , chatToolCalls :: [ToolCall]
  , chatToolResult :: Maybe ToolResultRef
  , chatLogprobs :: [Logprob]
  }

data GeneratePart = GeneratePart
  { generateContent :: Text
  , generateThinking :: Maybe Text
  , generateToolCalls :: [ToolCall]
  , generateLogprobs :: [Logprob]
  }

-- | The complete single Chat reply or the terminal delta of a stream,
-- with optional inference metrics. Append a streamed 'finalMessage' once.
data ChatFinal = ChatFinal { finalMessage :: ChatPart, chatMetrics :: Metrics }

-- | The complete single Generate reply or the terminal delta of a stream,
-- with optional inference metrics. Append a streamed 'finalOutput' once.
data GenerateFinal = GenerateFinal { finalOutput :: GeneratePart, generateMetrics :: Metrics }

-- | Configured-server Generate completion and its deprecated continuation
-- token vector. Local raw generation does not emit a context. 'Nothing'
-- denotes an absent field and 'Just' @[]@ denotes an explicit empty array.
data NativeGenerateFinal = NativeGenerateFinal
  { nativeGenerateCompletion :: GenerateFinal
  , generateContext :: Maybe [Int64]
  }

-- | Optional inference metadata. Durations are integer nanoseconds.
data Metrics = Metrics
  { inferenceModel :: Maybe Text
  , inferenceCreatedAt :: Maybe Text
  , doneReason :: Maybe Text
  , totalDuration :: Maybe Int64
  , loadDuration :: Maybe Int64
  , promptEvalCount :: Maybe Int64
  , promptEvalCachedCount :: Maybe Int64
  , promptEvalDuration :: Maybe Int64
  , evalCount :: Maybe Int64
  , evalDuration :: Maybe Int64
  }
  deriving (Eq, Show)

-- | A nonempty scalar string or a nonempty batch. A blank string in a batch
-- still occupies one input slot.
data TextInputs = TextOne NonEmptyText | TextBatch (NonEmpty Text)

-- | Embedding inputs. The selected 'EmbedTarget' determines which forms
-- preparation permits.
data EmbedInput = TextInput TextInputs | MediaOne MediaItem | MediaBatch (NonEmpty EmbedItem) | EmptyBatch

data EmbedItem = EmbedText Text | EmbedMedia MediaItem

-- | Portable text inputs work with either chosen destination. Local
-- extensions also allow media and explicit empty batches, assuming a
-- locally served model and server with support for the selected input.
data EmbedTarget = PortableEmbed Destination | LocalEmbedExtensions
  deriving (Eq, Show)

data MediaItem = MediaItem (Maybe Text) (Maybe ByteString) (Maybe ByteString)

-- | Supply optional text, image bytes and audio bytes in that order.
-- At least one field must be nonempty. Preparation encodes the media bytes.
mediaItem :: Maybe Text -> Maybe ByteString -> Maybe ByteString -> Either InputError MediaItem
mediaItem text image audio =
  case (nonempty Text.null text, nonempty BS.null image, nonempty BS.null audio) of
    (Nothing, Nothing, Nothing) -> Left EmptyMediaItem
    (normalizedText, normalizedImage, normalizedAudio) ->
      Right (MediaItem normalizedText normalizedImage normalizedAudio)
  where
    nonempty isEmpty value = case value of
      Just item | not (isEmpty item) -> Just item
      _ -> Nothing

mediaItemFields :: MediaItem -> (Maybe Text, Maybe ByteString, Maybe ByteString)
mediaItemFields (MediaItem text image audio) = (text, image, audio)

data EmbedOptions = EmbedOptions
  { embedTruncate :: Maybe Bool
  , embedDimensions :: Maybe Int64
  , embedKeepAlive :: Maybe KeepAlive
  , embedModelOptions :: Maybe CheckedObject
  }

defaultEmbedOptions :: EmbedOptions
defaultEmbedOptions = EmbedOptions Nothing Nothing Nothing Nothing

data EmbedRequest = EmbedRequest Model EmbedInput EmbedOptions

-- | Build an embedding request, rejecting nonpositive dimensions.
-- Preparation checks the destination profile's input restrictions.
embedInput :: Model -> EmbedInput -> EmbedOptions -> Either InputError EmbedRequest
embedInput model input options
  | Just dimensions <- embedDimensions options, dimensions <= 0 = Left (NonPositiveDimensions dimensions)
  | otherwise = Right (EmbedRequest model input options)

embedRequestFields :: EmbedRequest -> (Model, EmbedInput, EmbedOptions)
embedRequestFields (EmbedRequest model input options) = (model, input, options)

data Embeddings = Embeddings
  { vectors :: [[Scientific]]
  , vectorWidth :: Maybe Int
  , embeddingMetrics :: EmbedMetrics
  }
  deriving (Eq, Show)

data EmbedMetrics = EmbedMetrics
  { embeddingModel :: Maybe Text
  , embeddingTotalDuration :: Maybe Int64
  , embeddingLoadDuration :: Maybe Int64
  , embeddingPromptEvalCount :: Maybe Int64
  }
  deriving (Eq, Show)

-- | One prompt for the legacy @POST /api/embeddings@ route. An empty prompt
-- explicitly requests the server's load-only behavior.
data LegacyEmbeddingsRequest = LegacyEmbeddingsRequest
  { legacyEmbeddingsModel :: Model
  , legacyEmbeddingsRunner :: Maybe Text
  , legacyEmbeddingsPrompt :: Text
  , legacyEmbeddingsKeepAlive :: Maybe KeepAlive
  , legacyEmbeddingsOptions :: Maybe CheckedObject
  }

-- | The ordered double-precision vector from the legacy route, possibly empty.
newtype LegacyEmbeddings = LegacyEmbeddings
  { legacyEmbedding :: [Double]
  }
  deriving (Eq, Show)

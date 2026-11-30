# Prepared native operations

The available pure API covers inference, embedding and blobs from 0.1.1.0
and adds discovery, management, System One, account and web operations in
0.1.2.0. The [development history](../CHANGELOG.md) records the reconciled
legacy baseline. The [offline example](../examples/Offline.hs) uses only
public modules and synthetic bytes.

## Available pure API

Use one pure package with `Ollama.Native.Contracts` for typed inputs, outputs
and codecs, `Ollama.Native.Operations` for preparation and status/response
interpretation, and `Ollama.Native.Framing` for NDJSON framing. The prepared types and request head have controlled
constructors.

```haskell
data PreparedSingle a
data PreparedStream part final
data PreparedUpload a

data RequestHead
requestMethod      :: RequestHead -> ByteString
requestPath        :: RequestHead -> ByteString
requestQuery       :: RequestHead -> ByteString             -- encoded, without '?'
requestDestination :: RequestHead -> Destination
requestContentType :: RequestHead -> Maybe ByteString
requestIdentity    :: RequestHead -> RequestIdentity
data Destination = ConfiguredServer | OllamaCloud
data RequestIdentity = ConfiguredByExecutor | SignedInServerAccount
                     | DirectCloudBearer | PublicCloudCatalog

data BodyBytes = NoBody | JSONBytes LazyByteString
singleRequest :: PreparedSingle a -> (RequestHead, BodyBytes)
streamRequest :: PreparedStream part final -> (RequestHead, BodyBytes)
uploadRequest :: PreparedUpload a -> (RequestHead, BlobDigest)

data SingleBody a
  = RequiredBody (ByteString -> Either ProtocolError a)
  | OptionalBody a (ByteString -> Either ProtocolError a)
  | RequireEmpty a

singleResponse :: PreparedSingle a -> Int -> Either UnexpectedStatus (SingleBody a)
uploadResponse :: PreparedUpload a -> Int -> Either UnexpectedStatus (SingleBody a)
interpretBody :: SingleBody a -> ByteString -> Either ProtocolError a

data Record part final = Progress part | Terminal final
streamResponse :: PreparedStream part final -> Int
               -> Either UnexpectedStatus (ByteString -> Either ProtocolError (Record part final))
```

An executor sends the exact prepared method, origin-relative path, query, media
type and JSON bytes, or streams an octet body for a prepared upload. It resolves
the destination using its own connection configuration. Shared operations can
take a destination at preparation time when both profiles define the operation.
Local-only or cloud-only functions fix it. Credentials and TLS configuration
belong to the executor. Apply the typed response view to the actual status
before reading for success. Zero bytes select the stored outcome for
`OptionalBody` or `RequireEmpty`. A required JSON body with zero bytes yields
a missing-body error, and a nonempty body on `RequireEmpty` yields an
unexpected-body error. JSON whitespace alone is a nonempty body. Unaccepted
statuses return `UnexpectedStatus` with the numeric code. An executor can
collect a bounded error body for policy-specific diagnostics. Any
operation-specific JSON provider error in an accepted response is distinguished
from a decoding error by that operation's decoder. `interpretBody` applies
the selected body rule directly to strict bytes. Usage carries an ordered
encoded query. Other prepared requests have an empty query. Streaming
consumers handle record framing and completion after `streamResponse`
accepts the actual status.

## Inference

Build a typed `ChatInput` from a model, ordered messages and chat options,
or a `GenerateInput` from a model, prompt, system text and generation options.
These inputs carry the request fields and have no stream flag. Options include
schema/JSON output, thinking, logprobs and model options. Chat messages can
carry images and tool calls, and generate can carry images, suffix and raw
mode. Each preparation function writes one explicit `stream` bit. It also
selects HTTP 200 and the corresponding JSON or NDJSON decoder. Capture
request-dependent settings such as requested logprobs during preparation.
The prepared decoder projects logprobs when requested. The options records
provide defaults with each optional field omitted. Schema, model options,
tool parameters and tool arguments reuse checked JSON objects. Tool arguments
from responses retain the original member order and number spelling when
encoded into chat history. Tool result references preserve the provider's
optional tool name and call ID. Images are supplied as bytes and encoded
as base64.
Absent thinking settings omit the field. Preserve an explicit provider
default as JSON null where the profile permits it, alongside booleans and
nonempty model-defined levels. See the [destination and model support notes](native-coverage.md#inference-destination-and-model-support)
for hosted structured output and other provider limitations.

```haskell
chatInput     :: Model -> [Message] -> ChatOptions -> ChatInput
generateInput :: Model -> Text -> Text -> GenerateOptions -> GenerateInput
data ThinkSetting = UseModelDefault | ThinkEnabled Bool | ThinkAt NonEmptyText

prepareChat        :: Destination -> ChatInput -> PreparedSingle ChatFinal
prepareChatStream  :: Destination -> ChatInput -> PreparedStream ChatPart ChatFinal
prepareGenerate       :: Destination -> GenerateInput -> PreparedSingle GenerateFinal
prepareGenerateStream :: Destination -> GenerateInput -> PreparedStream GeneratePart GenerateFinal

data ChatFinal     = ChatFinal     { finalMessage :: ChatPart, chatMetrics :: Metrics }
data GenerateFinal = GenerateFinal { finalOutput  :: GeneratePart, generateMetrics :: Metrics }
```

A part contains content, optional thinking, tool calls and logprobs. Include
role in chat parts. Metrics carry optional terminal reason, token counts and
durations, with integer nanoseconds for durations. Single mode requires
`done:true` and the part contains the complete response. In streamed mode
`Progress` supplies each nonterminal part. `Terminal` contains any final delta
and metrics. Append the final delta once in an application that accumulates
text. Keep all progress in the caller's fold so displaying a long stream
does not require retaining it. A valid `done:true` terminates inference,
including an empty final part. In-band `{"error":"model stopped"}` terminates
with a provider error. A mixed success/error record is malformed.

The pure framer exposes one record at a time:

```haskell
data Framer
data FrameStep = NeedInput Framer | Frame ByteString ByteString
startFraming  :: PositiveByteCount -> Framer
positiveByteCount :: Int -> Maybe PositiveByteCount
frameNext     :: Framer -> ByteString -> Either FrameError FrameStep
finishFraming :: Framer -> Maybe ByteString
```

`Frame raw rest` splits at LF with `rest` starting after the delimiter. The
executor uses a fresh framer for `rest` only after the protocol consumer
requests another record. Split records accumulate across reads. Keep CR in the
frame for exact relay and accept it as JSON whitespace when decoding CRLF.
Skip whitespace-only records in the interpreter. At EOF consider a nonblank
unterminated tail once. A malformed tail is a decode failure. A well-formed
tail without terminal evidence, blank tail, or EOF between records before
termination yields `PrematureEOF`. A terminal record wins over any remaining
bytes in the same read, including a malformed or oversized next record. No
further frame checks or transport reads occur after completion, caller stop,
or an error. Framing limits apply to pending bytes of one record before decode.
Choose byte limits in application policy. The transport owns reads,
cancellation and cleanup. Here `PrematureEOF` names an application-level
outcome. The framer reports buffered bytes, and the decoder reports protocol
evidence for one record.

### Offline inference fixtures

Send `messages:[{"role":"user","content":"Say hello"}]` to `/api/chat` and
`prompt:"Say hello"` to `/api/generate`, with model `fixture`. The four prepared
variants supply the matching `stream` bit. All success fixtures use status 200.

| Mode | Response records in wire order | Expected interpretation |
| --- | --- | --- |
| Chat single | `{"message":{"role":"assistant","content":"Hello!"},"done":true,"eval_count":2}` | Whole message and count 2 |
| Generate single | `{"response":"Hello!","done":true,"total_duration":17}` | Whole output and 17 ns |
| Chat stream | `{"message":{"role":"assistant","content":"Hel"},"done":false}` LF `{"message":{"role":"assistant","content":"lo!"},"done":true,"eval_count":2}` LF | Progress `Hel`, then completed with `lo!` and count 2 |
| Generate stream | `{"response":"Hel","done":false}` LF `{"response":"lo!","done":true,"total_duration":17}` LF | Progress `Hel`, then completed with `lo!` and 17 ns |
| Generate stream error | `{"response":"Hel","done":false}` LF `{"error":"model stopped"}` LF | Progress then provider failure |
| Generate stream EOF | `{"response":"Hel","done":false}` LF then EOF | Progress then premature EOF |
| Caller stop | Generate stream success bytes, return `Stop` after `Hel` | Caller stopped, even with terminal bytes already buffered |
| Early completion | Generate stream success bytes and an invalid or oversized line in the same read | Completed with the terminal delta and metrics |
| Split terminal | Split `"lo!"` over two reads and omit the final LF | Same completion on EOF |

## Embeddings

```haskell
data TextInputs = TextOne NonEmptyText | TextBatch (NonEmpty Text)
data EmbedInput = TextInput TextInputs | MediaOne MediaItem
                | MediaBatch (NonEmpty EmbedItem) | EmptyBatch
data EmbedItem  = EmbedText Text | EmbedMedia MediaItem
data EmbedTarget = PortableEmbed Destination | LocalEmbedExtensions
data Embeddings = Embeddings
  { vectors :: [[Scientific]], vectorWidth :: Maybe Int, embeddingMetrics :: EmbedMetrics }

mediaItem :: Maybe Text -> Maybe ByteString -> Maybe ByteString
          -> Either InputError MediaItem  -- text, image bytes, audio bytes
embedInput :: Model -> EmbedInput -> EmbedOptions -> Either InputError EmbedRequest
prepareEmbed :: EmbedTarget -> EmbedRequest -> Either InputError (PreparedSingle (Reply Embeddings))
```

`MediaItem` is constructed from optional text and image/audio values, with
at least one usable field. Media bytes are encoded as base64 in a single object
or an array of mixed items. The selected provider profile must support the
chosen input form. Keep `EmbedOptions` typed, with positive dimensions when
supplied. Preparation freezes `POST /api/embed` JSON and a decoder specialized
to the number of encoded items. One scalar has count one. In a batch each entry
occupies one slot even when it carries several modalities. Validate HTTP 200,
vector count, nonempty vectors and equal vector widths in that order after
structural JSON decoding. Capture count without copying the request into the
decoder. The pinned local handler produces the requested positive width on
nonempty success by shortening wider vectors and rejecting requests wider
than the native vector or disallowed by the runner. The shared decoder
requires consistent widths across the batch. A validated `Reply` retains the
exact bytes for CLI JSON output.

The [coverage map](native-coverage.md#embedding-input-profiles) records the
empty-input and multimodal evidence. `LocalEmbedExtensions` assumes a model
served locally by the configured server under the pinned profile. It accepts
both media inputs and an explicit `EmptyBatch`. The latter sends `[]` with
expected count zero and accepts `embeddings:[]` with no vector width.
`PortableEmbed` permits only text input.
The scalar constructor requires nonempty text. Preserve a blank string inside
a nonempty array as a counted item. The baseline permits a scalar empty string
at request construction and rejects an empty vector array on decode.

| Submitted input | HTTP 200 body | Expected result |
| --- | --- | --- |
| `"input":"hello"` | `{"embeddings":[[0.25,-0.5]]}` | One vector of width two |
| `"input":["hello","world"]` | `{"embeddings":[[0.25],[-0.5]]}` | Two vectors of width one |
| Same batch | `{"embeddings":[[0.25]]}` | `EmbeddingCardinality 2 1` |
| Same batch | `{"embeddings":[[0.25],[-0.5,0.5]]}` | Unequal widths |
| `"input":[]` on pinned local profile | `{"model":"fixture","embeddings":[]}` | Zero vectors, absent width |
| `"input":["q",{"text":"q","image":"AA==","audio":"AQ=="}]` | `{"embeddings":[[0.25],[-0.5]]}` | Two vectors in input order in the model-capable profile |

The media fixture illustrates JSON shape and decoder evidence. Its bytes are
synthetic and carry no promise about a model accepting those media contents.

## Blobs

```haskell
prepareBlobHead   :: BlobDigest -> PreparedSingle BlobPresence
prepareBlobUpload :: BlobDigest -> PreparedUpload BlobUpload
```

Use the existing canonical SHA-256 digest and encode it as one path segment in
`/api/blobs/<digest>`. The local `HEAD` sends no body. The local `POST`
declares `application/octet-stream`. Preparation supplies no file or handle.
The status views return `RequireEmpty` with the following outcomes. Interpret
the bytes the HTTP layer delivers for HEAD, where HTTP suppresses response
content even if a server's handler builds an error document.

| Method | Status | Delivered body | Outcome |
| --- | --- | --- | --- |
| HEAD | 200 | empty | `BlobPresent` |
| HEAD | 404 | empty | `BlobAbsent` |
| POST | 200 | empty | `BlobExisting` |
| POST | 201 | empty | `BlobCreated` |
| POST | 201 | `{}` | Unexpected body |
| POST | 404 | any | Unexpected status |

An offline upload fixture can pair ASCII `abc` with
`sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad`.
Use the same prepared upload to interpret both simulated empty replies.
The digest and request head are the extent of the pure upload request view.

## Discovery and model management

All requests in this section admit HTTP 200. Catalog, runtime and version
use GET with no body or request content type. Show and management send JSON.

| Preparation | Method and path | Destination | Result |
| --- | --- | --- | --- |
| `prepareTags` | `GET /api/tags` | Configured server or public Ollama Cloud catalog | `Reply [AvailableModel]` |
| `prepareShow` | `POST /api/show` | Configured server | `Reply ShowResult` |
| `preparePS` | `GET /api/ps` | Configured server | `Reply [RunningModel]` |
| `prepareVersion` | `GET /api/version` | Configured server | `Reply ServerVersion` |
| `prepareCreate`, `prepareCreateStream` | `POST /api/create` | Configured server | Single or streamed `Reply Progress` |
| `preparePull`, `preparePullStream` | `POST /api/pull` | Configured server | Single or streamed `Reply Progress` |
| `preparePush`, `preparePushStream` | `POST /api/push` | Configured server | Single or streamed `Reply Progress` |
| `prepareCopy` | `POST /api/copy` | Configured server | `Maybe (Reply CopyStatus)` |
| `prepareDelete` | `DELETE /api/delete` | Configured server | `()` |

Build a show request with `defaultShowInput model verbose`. Match on
`ShowModel description` for the default selection or `SelectRunner runner`.
For local models, selecting `AllManifests` with `showSelection` returns
`ShowAllManifests result`. Use `showManifestDescriptions` to read the child
entries and `showChildDescription` to access each model's full description.
The configured server clears the manifest selection when proxying an
explicit cloud reference, so those requests return `ShowModel`.
[Show fields and provider profiles](native-coverage.md#discovery-and-lifecycle-fields).

Build create requests with a model and `parseCreateConfig`. Pull takes
`PullInput` with a model, optional runner and registry `insecure` flag.
Push takes `PushInput` with a model and the registry flag. The flag is
part of the request to the configured server. The executor still owns its
connection policy.

Single preparation writes `"stream":false`. Stream preparation writes
`"stream":true`. Both modes recognize only the exact status text `success`
as completion. Other nonblank statuses remain open-ended and expose optional
digest, total and completed values. A valid progress-only single response
yields `IncompleteSingle`. Lifecycle responses preserve the reusable
`decodeProgress` envelope handling, including provider errors and validation
of progress fields. An executor uses the same framer for lifecycle and
inference records. EOF before terminal evidence yields premature EOF.
Completion or a caller stop takes precedence over subsequent bytes in the
current chunk.

Copy accepts zero bytes or a JSON status response. Its status can contain
warning text. Delete requires zero bytes. Both select the rule using the
actual HTTP status.

## System One, account and web services

| Preparation | Method and path | Destination | Result |
| --- | --- | --- | --- |
| `prepareSystemOne` | `POST /v1/systemone` | Configured server or direct cloud | `SystemOneResponse` |
| `prepareUsage` | `GET /api/usage` | Configured-server proxy or direct cloud | `Reply Usage` |
| `prepareBalance` | `GET /api/balance` | Configured-server proxy or direct cloud | `Reply Balance` |
| `prepareWebSearch` | `POST /api/web_search` | Direct cloud | `Reply [SearchResult]` |
| `prepareWebFetch` | `POST /api/web_fetch` | Direct cloud | `Reply FetchResult` |

All five require a response body at HTTP 200. Both GET requests send no
body or request content type. System One closes over the submitted request
and checks response answer names, types, choice alternatives and ordered
score definitions against those questions. Profile-specific model, question
and size limits are provider-owned. Usage closes over the submitted
`UsageQuery` to check range, scope, grouping and continuous bucket coverage.
It adapts the legacy encoder's leading `?` to the executor query view while
keeping parameter order. For example, `UsageQuery Days7 Team True` prepares
the path `/api/usage` and query `range=7d&scope=team&group_by=model`.

`requestIdentity` identifies the pinned local account proxies as
`SignedInServerAccount`. The server uses its signed-in identity for the
upstream account request. `DirectCloudBearer` identifies direct-cloud
requests that use a caller API key. `PublicCloudCatalog` identifies the
documented public catalog. `ConfiguredByExecutor` leaves normal configured
server connection policy with the executor. The same typed views are
available in both profiles of System One, usage and balance. See the
[service profile notes](native-coverage.md#decision-account-and-web-profiles).

## Future design: effectful execution

`Client`, `runSingle`, `runStream`, the raw relay functions and upload
execution are future design. None are exports of this package. An effectful
client package could depend on these pure contracts and own transport,
credentials and resource lifetimes. The signatures below sketch that design.

```haskell
data Client
data StreamControl = Continue | Stop
data StreamEnd final = ProviderCompleted final | CallerStopped
data ExecutionError
  = StatusError UnexpectedStatus
  | ProtocolFailure ProtocolError
  | FramingFailure FrameError
  | PrematureEOF
  | TransportFailure TransportError
  | UploadFailure UploadError

runSingle :: Client -> PreparedSingle a -> IO (Either ExecutionError a)
runStream :: Client -> PreparedStream part final -> (part -> IO StreamControl)
          -> IO (Either ExecutionError (StreamEnd final))

data UploadSource
verifiedFileSource :: FilePath -> UploadSource
runUpload :: Client -> PreparedUpload a -> UploadSource -> IO (Either ExecutionError a)

data RawHead
rawStatus :: RawHead -> Int
rawHeaders :: RawHead -> [(ByteString, ByteString)]
data RawBody
readRaw :: RawBody -> IO (Either TransportError (Maybe ByteString))

withRawSingle :: Client -> PreparedSingle a -> (RawHead -> RawBody -> IO b)
              -> IO (Either TransportError b)
withRawStream :: Client -> PreparedStream part final -> (RawHead -> RawBody -> IO b)
              -> IO (Either TransportError b)
```

The proposed executor would wrap the pure `ProtocolError` for malformed
responses, in-band provider errors, body-rule violations, incomplete single
responses and embedding shape errors. `TransportError` would distinguish opening and reading
failures, including timeouts. Callback exceptions and asynchronous
cancellation unwind the executor's bracket. Explicit `Stop` after a progress
event returns `CallerStopped` and closes the body. A terminal part is returned
once as a result, without a progress callback. A typed caller must handle
that final part. The executor opens and closes each response and its upload
source within the operation. A verified file source opens a regular file,
takes a bounded-memory snapshot while hashing, rejects digest mismatch,
streams the same snapshot with the verified length, and releases the source
and snapshot on every exit. Errors from reading or verifying the file have
their own upload failure. A source is consumed inside `runUpload`, so
the caller never borrows a handle to pass to a later request.

The raw functions hand the callback the actual status, headers and an
incremental reader, even on an unaccepted status. The response mode and
prepared bytes still come from the operation. The callback owns status
mapping and any validation it chooses. Raw reads preserve bytes and signal
clean EOF with `Right Nothing`. The reader is single-consumer and valid
only during the callback. Its implementation guards against use after
the callback with a closed-scope error before touching the HTTP reader.
The executor closes on return, downstream abort, or exception. A bracket
must surround actual streaming writes. Returning a deferred response body
for later execution would violate this lifetime.

## Names and release boundaries

Version 0.1.1.0 adds the three Native modules and keeps reconciled imports,
signatures, exact request bytes, decoder outcomes and error precedence,
including number checks before duplicate key or schema validation. Common
primitives re-export their original definitions. The Native modules provide
structured errors and the broader inference and embedding contracts.
Model capability decisions and tool execution remain application code.
Replacement or removal of legacy exports would require a PVP breaking
release. Consumer migrations and the separately versioned executor remain
future work.

Version 0.1.2.0 leaves the legacy and 0.1.1.0 interfaces intact. The new
functions reuse the existing prepared representations and public executor
views.

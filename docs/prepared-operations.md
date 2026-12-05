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

Prepared Chat validates supplied metadata on every successful record, in
both the ordinary and opt-in native operations. It uses the same timestamp
and nonnegative integer count and duration checks as prepared Generate.
Metadata may be omitted. Completion metrics retain the original timestamp
text, and opt-in native progress also exposes that text with the remote
origin fields. This tightens prepared Chat replies that previously passed
with malformed metadata. The frozen `Ollama.Chat` codec retains its
best-effort metadata projection.
[Pinned Chat response type](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/api/types.go#L646-L691) ·
[Legacy Chat codec](../src/Ollama/Chat.hs)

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

## Native Generate contract decisions

These decisions apply to `prepareGenerate` and `prepareGenerateStream` for
native text generation. The evidence uses Ollama revision
`8ae8acb81afba9c3c67adf08190964eb7d1207ef`, the pin used by this package's
coverage map, and Python SDK revision `29b7d09d10df5e46810af4d7f1742ccd6ae0a290`.
Server behavior below comes from tracing the pinned source. The fixtures
exercise the public prepared operations offline at HTTP 200.
[Ollama pin](https://github.com/ollama/ollama/commit/8ae8acb81afba9c3c67adf08190964eb7d1207ef) ·
[Python SDK pin](https://github.com/ollama/ollama-python/commit/29b7d09d10df5e46810af4d7f1742ccd6ae0a290) ·
[Fixtures](../test/NativeSpec.hs)

The compatibility baseline is `5965f650a216f79d350f7cdf71206684891fb6d4`.
The legacy Generate encoder has its own order. Its response codec requires a
text field, prioritizes a string error over metadata, rejects errors mixed
with core generation fields, accepts a reason on progress, and projects
detailed metrics and logprobs best effort. These legacy behaviors are
preserved byte for byte. The prepared verdicts below keep the exported types
and signatures. The PVP notes distinguish changes to observed behavior from
changes that would require a major version under the Haskell PVP.
[Legacy codec](../src/Ollama/Generate.hs) ·
[Legacy projections](../src/Ollama/GenerationFields.hs) ·
[Prepared baseline](https://github.com/black-belt-badger/ollama-api/blob/5965f650a216f79d350f7cdf71206684891fb6d4/src/Ollama/Internal/NativeInference.hs) ·
[Haskell PVP](https://pvp.haskell.org/#version-numbers)

### 1. Request object key order

- **Documented protocol.** JSON object members are unordered. Ollama's examples
  lead with model and prompt, put thinking before the stream flag in the
  thinking example, and put format after the stream flag in the schema example.
  The examples illustrate values and how to request modes.
  [RFC 8259](https://www.rfc-editor.org/rfc/rfc8259.html#section-1) ·
  [Generate examples](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/docs/openapi.yaml#L1318-L1379)
- **Observed upstream.** The handler binds request JSON to named Go fields,
  then decodes the raw member named `think` by itself. The Go client sends
  a JSON-encoded `GenerateRequest`, whose field declaration order is another
  example of serialization order.
  [Handler binding](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L308-L329) ·
  [Go request type](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/api/types.go#L65-L136) ·
  [Go client](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/api/client.go#L170-L185)
- **Verdict and fixtures.** Emit prepared top-level keys in the
  documentation-oriented order `model`, `prompt`, `suffix`, `images`, `system`,
  `think`, `stream`, `raw`, `format`, `keep_alive`, `options`, `logprobs`,
  `top_logprobs`, omitting fields according to their existing rules. Exact-byte
  fixtures cover both stream flags. For example, checked options
  `{"seed":42,"temperature":0.8}` and `{"temperature":0.8,"seed":42}` both pass
  and keep their bytes. Duplicate members remain malformed under the
  library's JSON policy.
- **Alternatives and PVP.** Retaining the old top-level order or sorting keys
  would send equivalent JSON. The chosen convention changes prepared request
  bytes when affected options are present. Code that compares whole request
  bytes can observe the reorder. The Haskell interface has no PVP major change.

### 2. Metrics and log probabilities

- **Documented protocol.** The JSON and NDJSON schemas describe optional model
  text, an ISO 8601 creation timestamp, integer token counts and durations
  measured in nanoseconds. The guide describes terminal statistics and the
  single-response schema specifies logprobs when enabled. It describes token
  strings, numeric log probabilities, integer byte arrays and arrays of
  alternatives. The stream schema leaves out the logprobs property.
  [Generate schemas](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/docs/openapi.yaml#L116-L204) ·
  [Logprob schemas](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/docs/openapi.yaml#L805-L839) ·
  [Generate guide](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/docs/api.md#L98-L125)
- **Observed upstream.** The server emits optional metrics from runner
  counters and timings, fills overall durations at completion, and can
  stream logprobs on progress even with no visible delta. With
  `stream:false` it concatenates content and thinking and accumulates
  logprobs from every chunk. Go uses float64 scores, and the server produces
  integer octets from token bytes. Empty optional slices may be omitted.
  [Chunk and terminal construction](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L760-L837) ·
  [Single-response aggregation](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L854-L892) ·
  [Go token types](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/api/types.go#L623-L642) ·
  [Server byte conversion](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/logprob.go#L8-L44)
- **Verdict and fixtures.** Validate present known metrics on every success
  record and project them at completion. Accept absent metrics, zero and
  positive `Int64` counts and durations. Accept complete extended and basic
  ISO 8601 calendar timestamps with `Z` or a numeric offset. Fixtures include
  `2024-01-01T01:01:01Z`, `2023-08-04T08:52:19.385406455-07:00`,
  `20230804T155219Z` and `20230804T085219-0700`. The hour-only offset
  spelling, such as `-07`, is also accepted. Reject offset hours above 23 or
  minutes above 59, including `+99:99`, `-2400` and `+0060`, in single replies
  and in progress and terminal stream records. Fractional seconds may use a
  period or comma. At `24:00:00` every fractional digit must be zero, including
  digits beyond picosecond precision. A `:60` second must fall in the last
  minute of a UTC month after applying the offset. The pure decoder checks
  that placement without consulting a leap-second announcement table.
  `2024-01-01T24:00:00.0000000000000Z` and `20170101T054460,5+0545` are
  valid, while `20240101T240000,0000000000001-0700` and
  `2016-12-31T23:59:60-07` are malformed. Pass at most 12 fractional digits
  to the calendar parser and preserve the original text. The 16,000-digit
  fixtures exercise all three paths within an allocation budget. Reject
  invalid timestamps and null, fractional, negative, out-of-range or
  wrong-type counts and timings.
  [ISO 8601 basic date-time forms](https://datatracker.ietf.org/doc/html/draft-calconnect-vobject-vformat-04#section-5.4.8.4) ·
  [RFC 3339 numeric offset ranges](https://www.rfc-editor.org/rfc/rfc3339.html#section-5.6) ·
  [ISO 8601-1:2019 Amendment 1, clauses 3.1.1.24 and 5.3.2](https://preview.sist.si/sist-preview/81801/f527872a9fe34281ae3a4af8e730f3f8/ISO-8601-1-2019-Amd-1-2022.pdf) ·
  [RFC 3339 leap-second placement](https://www.rfc-editor.org/rfc/rfc3339.html#section-5.7)

  With logprobs requested, absent or empty arrays contribute no entries. Accept
  `[{"token":"x","logprob":-0.25,"bytes":[0,255],"top_logprobs":[{"token":"y","logprob":0}]}]`
  and validate every generated or alternative token. A requested null
  array, missing token or score, positive score, float64 overflow, byte
  outside 0–255, or malformed alternative makes the record malformed.
  Finite nonpositive scores and integer octets are the library's validation of
  log probabilities and bytes. Unrequested logprobs are unprojected, so
  both the valid array and `{"logprobs":null}` as a member of a success
  record yield no typed entries. Whole-document checks still apply,
  including duplicate keys inside unrequested fields.
- **Alternatives and PVP.** Terminal-only validation would miss invalid
  progress metrics. Dropping malformed requested entries could make a partial
  probability sequence look complete. Validating unsolicited entries could
  make an unused field reject a reply. The stricter prepared metric checks
  reject malformed inputs that previously passed. Exported types are unchanged,
  so the fix requires no PVP major change.

### 3. Missing and empty terminal response

- **Documented protocol.** The guide illustrates an explicit empty string for
  a terminal stream record and for loading or unloading a model. The newer
  streaming guide also shows a terminal record carrying the last text delta.
  The OpenAPI success schemas type `response` as a string and omit it from
  required fields.
  [Bundled Generate guide](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/docs/api.md#L98-L125) ·
  [Load and unload examples](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/docs/api.md#L434-L484) ·
  [Streaming guide](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/docs/api/streaming.mdx#L5-L23) ·
  [Success schemas](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/docs/openapi.yaml#L116-L204)
- **Observed upstream.** The server's Generate response has a string field
  serialized even when empty. An empty prompt with `keep_alive:0` selects
  unload, while the ordinary empty-prompt path loads the model. Both return
  one JSON object. On input, the Go SDK unmarshals into a zero-valued struct,
  so omitted text and an explicit empty string both produce empty Go text.
  The Python SDK's optional text defaults to `None`, preserving the
  distinction between omission and an explicit empty string.
  [Go response type](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/api/types.go#L1122-L1162) ·
  [Unload path](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L479-L490) ·
  [Load path](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L565-L574) ·
  [Go SDK](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/api/client.go#L269-L285) ·
  [Python SDK response](https://github.com/ollama/ollama-python/blob/29b7d09d10df5e46810af4d7f1742ccd6ae0a290/ollama/_types.py#L275-L290)
- **Verdict and fixtures.** Preserve prepared acceptance pending an owner
  decision on exposing field presence. `{"response":"","done":true}` carries
  valid empty text. Separately, `{"done":true}` omits text and follows the
  existing prepared fallback to empty text. This fallback is a library
  compatibility policy. `{"response":null,"done":true}` is malformed, as is
  `{"done":false}` without text. The fixtures cover explicit load and unload,
  a nonempty terminal delta, and empty and omitted terminal text separately.
- **Alternatives and PVP.** Requiring terminal text would match the local Go
  emitter and would reject previously accepted replies despite the optional
  schema and permissive SDKs. Exposing absence through
  `generateContent :: Maybe Text` would require a PVP major change to the
  public type. Both changes are deferred. Current prepared and legacy
  acceptance for this case stays as at the baseline.

### 4. Provider error with metadata

- **Documented protocol.** The error guide identifies an `error` message for
  JSON failures and in-band NDJSON errors. Its NDJSON example places the
  error in a distinct record after progress. The error schema has an
  `error` string and permits additional properties. Neither specifies
  precedence when one object also carries generation payload.
  [Error guide](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/docs/api/errors.mdx#L16-L36) ·
  [Error schema](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/docs/openapi.yaml#L1182-L1187)
- **Observed upstream.** The local stream writer uses an internal status to
  choose the HTTP status before the first record and serializes error text
  alone on its normal in-band path. The remote-model branch can emit a
  `signin_url` in an authorization error, or `StatusCode`, `Status` and
  `error` when serializing Go `StatusError`. The Go and streaming Python SDKs
  detect a nonempty error before decoding the success record. Cloud-proxied
  response bodies can originate outside the local Generate handler.
  [Local stream writer](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L2635-L2664) ·
  [Remote errors](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L452-L475) ·
  [Cloud proxy](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/cloud_proxy.go#L230-L280) ·
  [Go SDK](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/api/client.go#L221-L257) ·
  [Python SDK](https://github.com/ollama/ollama-python/blob/29b7d09d10df5e46810af4d7f1742ccd6ae0a290/ollama/_client.py#L185-L203)
- **Verdict and fixtures.** Treat `model`, `created_at` and extension fields
  such as `status` and `trace_id` as error context, yielding
  `ProviderError` for a string `error`. The context is unprojected.
  Keep the existing prepared rejection of ambiguous records that include
  `done`, `done_reason`, text, thinking, context tokens, tool calls, numeric
  metrics or logprobs alongside an error. For example,
  `{"error":"model stopped","model":"fixture"}` is a provider failure, and
  `{"error":"model stopped","response":""}` and
  `{"error":"model stopped","done":false}` are malformed. This is library
  policy for mixed records. Other HTTP statuses still go through the
  prepared status contract.
- **Alternatives and PVP.** The prepared baseline rejected even model and
  timestamp context. The context allowance changes those malformed outcomes
  to provider failures. Adopting SDK-style error precedence for
  contradictory success payloads would be a separate behavior change.
  Defer that change unless the owner identifies a provider contract that
  requires it. The interface has no PVP major change.

### 5. Nonterminal completion reason

- **Documented protocol.** The OpenAPI schemas describe a string reason for
  stopping and a boolean completion flag. They specify neither a conditional
  rule tying the two members together nor a closed set of reason strings.
  [Generate response and stream schemas](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/docs/openapi.yaml#L125-L183)
- **Observed upstream.** The local completion callback fills `done_reason`
  only on completion, and Go omits its zero value. The Python SDK
  describes a terminal-only reason and models it as an optional string
  independent of the flag. Go's struct unmarshal likewise imposes no
  cross-field check.
  [Server callback](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L774-L823) ·
  [Go response type](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/api/types.go#L1143-L1147) ·
  [Python SDK base response](https://github.com/ollama/ollama-python/blob/29b7d09d10df5e46810af4d7f1742ccd6ae0a290/ollama/_types.py#L230-L241)
- **Verdict and fixtures.** Let `done` classify the record. A string reason
  on `{"response":"delta","done":false,"done_reason":"future"}` leaves it
  as progress, yielding `IncompleteSingle` for a single response.
  `{"response":"","done":true,"done_reason":"future"}` retains the unknown
  reason in terminal metrics. A present number or explicit null fails the
  prepared string type check even on progress. Absent reasons remain optional.
- **Alternatives and PVP.** Rejecting a progress record solely for bearing a
  string reason would add a cross-field policy beyond the schema. A closed
  enumeration would lose future reason strings. The selected rule preserves
  string reasons and changes the outcome for incorrectly typed progress
  reasons previously ignored. It requires no PVP major change.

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

### Legacy embeddings

```haskell
prepareLegacyEmbeddings :: LegacyEmbeddingsRequest -> PreparedSingle (Reply LegacyEmbeddings)
legacyEmbedding :: LegacyEmbeddings -> [Double]
```

`prepareLegacyEmbeddings` sends `POST /api/embeddings` to the configured
server. Use `LegacyEmbeddingsRequest` with a `Model`, optional runner, one
`Text` prompt, optional `KeepAlive` and optional `CheckedObject` options.
The pinned handler forwards cloud model references before its local runner
and prompt handling. [Pinned request and reply types](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/api/types.go#L807-L829) ·
[Pinned handler](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L1434-L1494)

The JSON field order is `model`, `runner` when nonempty, `prompt`,
`keep_alive` when supplied, then `options`. The prompt always appears as
a string. On a fresh Go request, a missing or null prompt leaves the
empty string as its default. The prepared request expresses that case
with `"prompt":""`. Absent options encode as `"options":null`, matching
a nil Go map. An explicit empty options object encodes as
`"options":{}`. Supplied options preserve the checked object's bytes.
Keep-alive uses the shared `0`, `-1` or duration-string encoding.
[Go JSON marshalling rules](https://pkg.go.dev/encoding/json#Marshal) ·
[Go JSON unmarshalling rules](https://pkg.go.dev/encoding/json#Unmarshal)

HTTP 200 requires an exact JSON object with an `embedding` array of
finite double-precision numbers. The local handler sends
`{"embedding":[]}` when an empty prompt reaches it after successful
scheduling. An empty vector is a valid legacy reply. The typed result
keeps component order and the sign of negative zero. `Reply` retains the
exact delivered bytes.
A JSON error envelope at 200 yields `ProviderError`. An error object
that also contains `embedding` is malformed. Other statuses yield
`UnexpectedStatus` from `singleResponse`.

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

## Server readiness and status

These requests use `ConfiguredServer` and `ConfiguredByExecutor`. Each
sends an empty query and `NoBody` with no request content type.

| Preparation | Method and path | HTTP 200 body and result |
| --- | --- | --- |
| `prepareRootHead` | `HEAD /` | Zero bytes, returning `()` |
| `prepareRoot` | `GET /` | Exact plain text `Ollama is running`, exposed as `ServerReadiness` via `readinessText` |
| `prepareVersionHead` | `HEAD /api/version` | Zero bytes, returning `()` |
| `prepareTagsHead` | `HEAD /api/tags` | Zero bytes, returning `()` |
| `prepareStatus` | `GET /api/status` | JSON, returning `Reply ServerStatus` |

Other statuses yield `UnexpectedStatus`. Pass the delivered bytes to
`interpretBody`. Any bytes on a HEAD 200 yield `UnexpectedBody`. Both GETs
require a body and yield `MissingBody` on zero bytes. For the root GET, any
nonempty bytes other than the exact message yield `MalformedResponse`.

For status, use `serverCloudStatus (replyValue reply)` to read the
`CloudStatus`. It requires a Boolean `cloudDisabled` and text `cloudSource`,
which may be empty. `Reply` retains the bytes and JSON document. A JSON
provider error envelope with a string `error` yields `ProviderError`.
Invalid JSON or a mismatched status schema yields `MalformedResponse`.
Connection settings and request execution belong to the application.

## Discovery and model management

All requests in this section admit HTTP 200. Catalog, runtime and version
use GET with no body or request content type. Show and management send JSON.

| Preparation | Method and path | Destination | Result |
| --- | --- | --- | --- |
| `prepareTags` | `GET /api/tags` | Configured server or public Ollama Cloud catalog | `Reply [AvailableModel]` |
| `prepareShow` | `POST /api/show` | Configured server | `Reply ShowResult` |
| `prepareTagsDiscovery` | `GET /api/tags` | Configured server or public Ollama Cloud catalog | `Reply [TagDiscovery]` |
| `prepareShowDiscovery` | `POST /api/show` | Configured server | `Reply ShowDiscoveryResult` |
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

### Opt-in discovery projections

Use `prepareTagsDiscovery` and `prepareShowDiscovery` for best-effort
catalogues. They use the same request metadata and exact body bytes as
`prepareTags` and `prepareShow`, including the full model reference and
explicit `verbose:false` when selected. The strict operations accept HTTP
200. The discovery operations select a required JSON body for statuses
200 through 299. Zero bytes yield `MissingBody`, a provider error envelope
yields `ProviderError`, and statuses outside that range yield
`UnexpectedStatus`.

Tags requires a `models` array of objects. Entries retain their order,
duplicates and exact name spelling. Names and other ordinary metadata are
optional. Sizes accept integral numbers across the full unsigned 64-bit
range. Missing, null or malformed ordinary metadata maps to `Nothing`.
Within a details object each `ModelDetails` field is projected independently.

Show projects details, capabilities, thinking and remote markers from
the selected model object. A local `AllManifests` request requires a
`manifests` array of objects and projects each runner and description.
An explicit cloud reference uses the single-model projection.

Remote markers, capabilities and thinking use `DiscoveryField`. Missing or
null fields give `DiscoveryUnknown`, type mismatches give
`DiscoveryMalformed`, and well-typed fields give `DiscoveryPresent`.
A capabilities array with any non-string element is malformed as a whole.
Thinking modes are boolean toggles or provider-defined text levels. The
advertised modes and default are checked independently. The typed results
report provider values for the caller to interpret when selecting models.
Each successful `Reply` retains the full JSON document and original bytes.

### Model management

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
The prepared usage decoder requires supplied token counts to be nonnegative
integers across totals, buckets and their breakdowns. Missing or null
optional metrics yield `Nothing` and the reply retains the delivered bytes.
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

## Pinned native field options

For configured-server inference, pass `InferenceControls` to
`prepareNativeChat` or `prepareNativeGenerate` and their streaming
counterparts. Start with `defaultInferenceControls` and set
`inferenceRunner` to select a manifest. Set `inferenceTruncate` for
prompt fitting and `inferenceShift` for context shifting. `Nothing` uses
the server default and `Just False` sends an explicit false. The pinned
server clears the runner selector when forwarding generation to a
remote provider. The opt-in decoders return `InferenceReply` around
each result, with model and creation time plus remote model and host
when the provider supplies them.

Both Native Chat operations accept an optional list of
`NativeToolDefinition` values between `InferenceControls` and
`ChatInput`. Each declaration contains the outer `type`, optional
Aeson `Value` for `items`, and optional `NativeToolFunction` for
`function`. A template-only declaration can omit `function`. Within
`NativeToolFunction`, each member is optional, and
`nativeToolFunctionName = Just ""` sends an explicit empty name. Go
chat templates can read the outer fields and see an empty function name
when the function or name is omitted or the name is explicitly empty.
`Nothing` uses the ordinary tools in `ChatInput`. A supplied list
replaces them, and `Just []` sends `"tools":[]` in both modes. In the
pinned Go chat-template path, `{{ json .Tools }}` renders `[]` for an
explicit empty array and `null` when the request omits `tools`.

Both Native Generate operations accept an optional Go prompt template
override followed by the deprecated `Maybe [Int64]` continuation
vector. `Nothing` omits `context` and `Just []` sends an empty array
explicitly. Read `generateContext` from the `NativeGenerateFinal` inside
the single result or stream terminal record and pass it to the next
request. `nativeGenerateCompletion` gives the output delta and metrics.
The pinned server rejects a template override or nonempty context
in raw mode and omits the continuation vector in local raw replies.

`prepareEmbedWithRunner` takes a runner and an `EmbedRequest` and
uses the local embedding profile, including ordered media batches and
load-only empty input. `prepareNativeTags` adds typed capabilities and
manifest details to each catalogue entry. `prepareNativePS` adds the
runner to each loaded model row. Both return `Reply` with the original
response bytes.

Use `nativeSystemOneFromRequest` to reuse a `SystemOneRequest`, or
`nativeSystemOneRequest` to submit JSON state, including scalars, and
questions with optional JSON instructions. The latter preserves the
original state and question bytes. Choice criteria require at least one
nonblank alternative key and accept JSON descriptions. Noul criteria can
be omitted, be null, or give JSON descriptions under `true` and `false`.
Score criteria accept 1–255 JSON values. The server applies the selected
renderer's limits.
`prepareNativeSystemOne` takes an optional runner
for the configured server. Its `Reply NativeSystemOneReply` includes
the bound answers in submitted question order, usage and the optional
cached prompt count. `NativeChoiceAnswer` lists probabilities in submitted
alternative order, including ties. `NativeScoreAnswer` returns the received
legend as `[Value]` in scale order, including structured values from Clef and rendered
strings from Kev. Legend and probability keys must cover the submitted
scale indices. For string-only criteria, the legend must contain the
original labels or the labels trimmed by Go's `strings.TrimSpace`. For
scales containing non-string criteria, the decoder binds legend values by
index and relays their provider-supplied contents. The decoder checks
question names and types, index coverage, probability ranges and totals,
and the score's scale range with a float64 rounding allowance at the
upper endpoint. Score, confidence and the meaning of structured legend
values come from the provider.
For up to 255 probabilities that are all multiples of `0.0001`, the decoder
allows a total difference from one of `0.00005` per alternative when that
exceeds the fixed `0.0001` tolerance. The legacy
`prepareSystemOne` uses string score criteria and legends, lists answers by sorted name and uses its fixed
`0.0001` tolerance. The opt-in decoder rejects error envelopes
containing success fields, including `prompt_eval_cached_count`.

`decodeNativeError` interprets fields from an original error body or NDJSON
record. For local Create, Chat or Generate, a failure before any progress
can return HTTP 503 with `{"error":"runtime unavailable"}`. Once the HTTP
200 stream starts, a failure ends it with an NDJSON record such as
`{"error":"runtime unavailable"}`. The transport supplies the HTTP status.
Remote-backed Chat and Generate can also return Go `StatusError`, for example
`{"StatusCode":429,"Status":"429 Too Many Requests","error":"rate limited"}`.
The opt-in decoder projects these two fields as `nativeErrorStatus` and
`nativeErrorStatusText`. It reads `signin_url` from sign-in errors and
preserves the original error text. `prepareMe`, `prepareSignout`,
`prepareDisconnect`, `prepareWebSearchExperimental` and
`prepareWebFetchExperimental` redact provider errors at HTTP 200 and
their documented error statuses. `prepareModelRecommendations` redacts
provider errors at HTTP 200.
See the [field inventory](native-coverage.md#field-inventory-at-v04019).

With `ConfiguredServer`, `prepareBalance` and `prepareUsage` preserve
the provider text in `ProviderError` when HTTP 200 contains a valid error
envelope. Their `singleResponse` accepts only HTTP 200 and returns
`UnexpectedStatus` for other statuses, including HTTP 401.

## Local account, session and experimental operations

The following operations target the configured server in Ollama v0.40.19.
Each has an empty query and requires a response body at HTTP 200.
[Pinned route table](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L2418-L2433).

| Preparation | Method and path | Request body | HTTP 200 result | Error body statuses |
| --- | --- | --- | --- | --- |
| `prepareMe` | `POST /api/me` | Absent | `Reply UserResponse` | 401, 500, 503 |
| `prepareSignout` | `POST /api/signout` | Absent | `()` from JSON `null` | 401, 500 |
| `prepareDisconnect` | `DELETE /api/user/keys/:encodedKey` | Absent | `()` from JSON `null` | 401, 500 |
| `prepareWebSearchExperimental` | `POST /api/experimental/web_search` | `query`, optional `max_results` | `Reply [SearchResult]` | 400, 401, 403, 429, 500, 502 |
| `prepareWebFetchExperimental` | `POST /api/experimental/web_fetch` | `url` | `Reply FetchResult` | 400, 401, 403, 429, 500, 502 |
| `prepareModelRecommendations` | `GET /api/experimental/model-recommendations` | Absent | `Reply ModelRecommendations` | |

Only the web proxies set `application/json` for the request. They reuse
the direct-cloud web request and success codecs. The account, session and web
requests carry the `SignedInServerAccount` identity hint. The server signs
its own upstream requests and the local web handlers discard a caller's
Authorization header. Recommendations use `ConfiguredByExecutor` and can
come from built-in defaults or the server cache.
[Pinned account and web handlers](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L2708-L2820),
[recommendation handler](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L2464-L2480).

The account reply includes a UUID, email, name, plan and optional biography,
avatar URL and first and last names. The local handler supplies `free` when
the upstream plan is blank. The deprecated DELETE alias calls the same
handler as `POST /api/signout`. That handler ignores the path parameter and
signs out the account associated with the server's own key. Pass a nonempty
segment using only `A–Z`, `a–z`, `0–9`, `-` and `_` to `prepareDisconnect`.
Preparation preserves the spelling verbatim and returns `InvalidEncodedKey`
for other input. It validates the path spelling without decoding any key.
[Pinned account type](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/api/types.go#L1180-L1190),
[signout handler](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L2790-L2820).

Recommendation children retain the model and description, optional context
length, maximum output tokens, VRAM bytes, required plan and thinking
metadata. Resource estimates are nonnegative integers. Zero is accepted,
and a missing or null estimate yields `Nothing`. Thinking choices and
defaults use booleans or named levels. The local handler populates
`recommendations` from its list cache or defaults.
If the cache serves an unsupported thinking descriptor, `recommendationThinking`
is `Nothing` for that entry, and the reply retains the ordered list and
the original bytes.
The SDK's shared response type also declares `mappings` for app-specific
routes. The pinned local handler emits only `recommendations`.
[Pinned recommendation types](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/api/types.go#L1016-L1045),
[pinned thinking type](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/types/model/thinking.go#L9-L15),
[pinned cache validation and cloning](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/model_recommendations.go#L317-L370).

The listed failure statuses require a JSON object with a string `error`.
At HTTP 200, a string `error` takes precedence over success fields. Both
produce `ProviderError "local Ollama returned an error"`. The status is the
one the application supplied to `singleResponse`. Provider messages, sign-in
URLs and parser details are discarded from typed errors. A malformed body
yields `MalformedResponse`, zero bytes yield `MissingBody`, and other
statuses yield `UnexpectedStatus`. The web proxy can pass through additional
upstream statuses. The application owns the raw response bytes and any
diagnostic handling for those responses.
[Pinned web proxy](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/cloud_proxy.go#L180-L259),
[upstream rate-limit fixture](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes_web_experimental_test.go#L128-L173),
[offline library fixtures](../test/NativeSpec.hs).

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

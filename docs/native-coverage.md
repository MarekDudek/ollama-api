# Native coverage profile

The design uses the upstream Ollama server, bundled API reference and Go SDK
at [`8ae8acb81afba9c3c67adf08190964eb7d1207ef`](https://github.com/ollama/ollama/commit/8ae8acb81afba9c3c67adf08190964eb7d1207ef).
The pinned [route table](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L2400-L2459),
[request types](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/api/types.go),
[Go client](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/api/client.go)
and [bundled docs](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/docs/api.md)
define the local profile. Separately, the hosted API references describe
`ollama.com` and may change independently of the local server. Use the
published contract for the named cloud destination. Both profiles depend
on model capabilities. Version 0.1.2.0 extends the prepared inference,
embedding and blob operations introduced in 0.1.1.0. The table distinguishes
prepared operations, a legacy codec and surfaces outside this package's
implemented contracts. Evidence is static.

| Classification | Surface | Coverage decision |
| --- | --- | --- |
| Prepared since 0.1.1.0 | `POST /api/chat`, `POST /api/generate` | JSON and NDJSON, native completion and metrics. Supports schema/options, thinking, tools, logprobs, image inputs, suffix/raw and keep-alive. See the inference profiles below. |
| Prepared since 0.1.1.0 | `POST /api/embed` | Scalar/batch inputs, ordered vectors and shape checks. The pinned local profile adds model-dependent media. |
| Prepared since 0.1.1.0 | `HEAD/POST /api/blobs/:digest` | Local existence and upload. Pinned handlers distinguish 200/404 and 200/201 respectively. [Blob handlers](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L2223-L2273). |
| Prepared since 0.1.2.0 | `GET /api/tags`, `POST /api/show`, `GET /api/ps`, `GET /api/version` | Catalog, model details, loaded models and version. Catalog supports both destinations. Show, runtime and version use the configured server. |
| Prepared since 0.1.2.0 | `POST /api/create`, `POST /api/copy`, `DELETE /api/delete`, `POST /api/pull`, `POST /api/push` | Local management. Create, pull and push bind single or NDJSON lifecycle decoding. Copy accepts status text or an empty 200. Delete requires an empty 200. [Copy handler](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L2173-L2220). |
| Prepared since 0.1.2.0 | `POST /v1/systemone` | Native decision API with request-bound answer validation. Configured-server and direct-cloud profiles have distinct model and size limits. |
| Prepared since 0.1.2.0 | `POST /api/web_search`, `POST /api/web_fetch`, `GET /api/balance`, `GET /api/usage` | Direct-cloud web services, and local account proxies or direct-cloud account requests. |
| Legacy codec only | Image-producing `POST /api/generate` records with `image` and optional progress | The legacy image-output contract remains server-specific. The pinned local generate handler rejects image-generation models. [Image contract](../src/Ollama/Image.hs), [pinned handler](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L493). |
| Prepared in 0.1.2.0 development | `HEAD /`, `GET /`, `HEAD /api/version`, `HEAD /api/tags`, `GET /api/status` | Configured-server readiness and status. HEAD replies deliver zero body bytes. The GETs return the root message and the server's current cloud settings. [Route table](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L2400-L2415), [status handler](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L2684-L2692), [status types](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/api/types.go#L1082-L1090). |
| Prepared in 0.1.2.0 development | `POST /api/me`, `POST /api/signout`, `DELETE /api/user/keys/:encodedKey`, `POST /api/experimental/web_search`, `POST /api/experimental/web_fetch`, `GET /api/experimental/model-recommendations` | Configured-server account, session, web proxy and recommendation contracts. [Request and response rules](prepared-operations.md#local-account-session-and-experimental-operations). |
| Prepared in 0.1.2.0 development | `POST /api/embeddings` | Configured-server legacy route with one prompt and one double-precision vector. [Request and response rules](prepared-operations.md#legacy-embeddings). |
| Absent | Deprecated generate `context` | [Pinned SDK types](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/api/types.go). |
| Absent | OpenAI `/v1/chat/completions`, `/v1/completions`, `/v1/embeddings`, `/v1/models` and `/v1/models/:model`, `/v1/responses` and compact, audio transcriptions/translations/speech. Anthropic `/v1/messages`. | External schemas and streaming protocols belong to separate adapters. [OpenAI compatibility](https://docs.ollama.com/api/openai-compatibility), [Anthropic compatibility](https://docs.ollama.com/api/anthropic-compatibility). |

## Discovery and lifecycle fields

- The documented direct-cloud catalog is public `GET /api/tags`. Prepared
  tags and runtime preserve the typed `AvailableModel` and `RunningModel`
  projections. Catalog capabilities and runner/length fields added to
  catalog/runtime details remain available in the full `Reply` document.
  The published show API describes the configured-server route. The pinned
  handler itself can proxy a cloud model reference and clears local runner
  and all-manifest options before proxying. [Hosted catalog](https://docs.ollama.com/cloud/models#model-names),
  [show reference](https://docs.ollama.com/api-reference/show-model-details),
  [pinned show handler](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L1761-L1857).
- Prepared show writes `model` and `verbose`, and optionally `runner`
  or `all_manifests`, `system` and checked `options`. The pinned handler
  uses a nonempty system override and applies options to the generated
  Modelfile. The deprecated request fields `name` and `template` are
  excluded. Legacy `encodeShow` still writes only model and verbose.
  `DefaultManifest` and `SelectRunner` return `ShowModel` with one
  `ShowDescription`. Its optional `manifests` array contains summaries with
  digest, runner, format and selected. For local models, `AllManifests`
  returns `ShowAllManifests` with an optional aggregate license and a
  `manifests` array of per-runner descriptions. Each entry has an optional
  runner and a full `ShowDescription` decoded from the same JSON object,
  including any nested manifest summaries. Explicit cloud references use
  `ShowModel` because the configured server clears the manifest option when
  proxying them. [Pinned types](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/api/types.go),
  [all-manifests handler](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/show_manifest.go),
  [cloud reference syntax](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/internal/modelref/modelref.go).

  A `ShowDescription` includes modelfile, system, messages, remote
  model/host, projector info, capabilities, voices and minimum version.
  Its details add runner, context length and embedding length to the common
  model details. Model/projector metadata, messages, tensors and thinking
  retain JSON objects. A missing or null `model_info` maps to `Nothing`.
  The original response bytes and document retain all fields.
  [pinned model info generation](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L1931-L2053).
- Create binds model and mode to the checked configuration. Accepted
  configuration keys are `from`, `list`, `remote_host`, `files`,
  `draft_files`, `quantize`, `draft_quantize`, `template`, `system`,
  `license`, `parameters`, `messages`, `renderer`, `parser`,
  `requires`, `capabilities` and `info`. File references use canonical
  blob digests. Other validated fragments keep their wire representation.
  The pinned handler limits creation quantization to safetensors imports
  and rejects LoRA adapters. The deprecated aliases `name` and
  `quantization` are excluded. Provider-specific combinations and
  parameter semantics, including rejection of `typical_p`, are checked
  by the server. [Pinned create handler](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/create.go).
- Pull writes `model`, `stream`, and an optional `runner`. Push uses
  `model` and `stream`. Both can send `insecure:true` for compatibility
  with the pinned handlers, which still pass the field to their registry
  options even though the SDK deprecates it for pull. A false flag omits
  the key. Deprecated model-name aliases and ignored embedded credentials
  are excluded. [Pinned transfer handlers](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L1496-L1620).

## Decision, account and web profiles

- System One uses a configured server to run a supported local decision
  model. Newer servers may also proxy a cloud model using server sign-in.
  Direct cloud uses the hosted model name and executor-provided bearer
  identity. The pinned local handler applies a 32 MiB body limit and a
  renderer-dependent text/schema cap. Hosted rules include up to 64
  questions, restricted question names and model-specific context and
  media limits. The common request codec preserves the questions in their
  submitted form and uses them to validate the answers in both profiles.
  [Pinned handler](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L958),
  [hosted decision profile](https://docs.ollama.com/capabilities/decision#use-a-cloud-model).
- The pinned account and experimental web proxies use the configured server's
  signed-in identity. Direct account and web requests use the executor's API
  key. The local web handlers discard the caller's Authorization header and
  sign their own requests to the hosted web paths. [Local proxies](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L2694-L2734),
  [hosted usage](https://docs.ollama.com/api/cloud-usage), [hosted balance](https://docs.ollama.com/api/balance),
  [hosted web APIs](https://docs.ollama.com/capabilities/web-search).

## Embedding input profiles

- The [hosted API reference](https://docs.ollama.com/api/embed) lists text or
  arrays of text. The pinned [bundled docs](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/docs/api.md#generate-embeddings)
  also describe local `text`, `image` and `audio` objects, alone or mixed
  with strings in a batch. The pinned handler base64-decodes media and
  forwards it to the selected runner, which determines model capability.
  It rejects `video`, unknown object keys and invalid field types.
- The pinned local server treats omitted or null input, an empty scalar
  string and an empty array as zero items. Once model resolution and
  scheduling succeed, it emits a 200 with an empty embedding array. A
  string inside an array occupies a slot even when empty. An object
  without text or media is rejected. The handler proxies a cloud model
  reference before local input interpretation, so the local rules give
  no guarantee for remote execution. [Pinned embedding handler](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L1037-L1164).
- `PortableEmbed` accepts a nonempty text scalar or a nonempty batch of
  text entries. `LocalEmbedExtensions` adds media and the explicit empty
  array, assuming a model served by the configured server under the pinned
  profile. The prepared decoder checks one vector per submitted item.
  The legacy module remains text-only and expects nonempty vectors.
  [Embedding design and fixtures](prepared-operations.md#embeddings).

## Inference destination and model support

- The hosted capability reference states that Ollama Cloud does not support
  structured outputs. The prepared request retains the supplied `format`
  bytes for either destination. Use a compatible configured server and
  model when depending on JSON or schema output. [Hosted structured outputs](https://docs.ollama.com/capabilities/structured-outputs).
- The pinned server selects thinking behavior and input modalities based
  on the model. Tools, images, logprobs, thinking levels and insert/suffix
  generation depend on provider and model support. Explicit JSON null for
  thinking requests the provider default. Raw generation omits the system
  field because the pinned server rejects a nonempty system override in raw
  mode. [Pinned Generate handler](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L444-L530),
  [pinned Chat handler](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L2910),
  [hosted thinking capability](https://docs.ollama.com/capabilities/thinking).
- The prepared Generate response rules and their offline fixtures are
  recorded in the [native Generate contract decisions](prepared-operations.md#native-generate-contract-decisions).

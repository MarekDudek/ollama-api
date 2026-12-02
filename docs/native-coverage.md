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
| Deprecated and supported | Generate `context` | `prepareNativeGenerate` and `prepareNativeGenerateStream` send the optional continuation vector and expose it in terminal replies. [Prepared operations guide](prepared-operations.md#pinned-native-field-options). |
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

## Field inventory at v0.40.19

This audit compares the pin with Haskell revision
`eb50001412819cee32631dfce5add62167796e6a`. There are **29 native method/path
pairs** registered by the configured server. The two direct-cloud web
targets called by its experimental proxies have separate entries below.
The Codex desktop wildcard, CORS middleware and compatibility adapters
represent separate interfaces.
[Route registrations](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L2400-L2459),
[web proxy targets](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L2708-L2734).

In the tables, request fields are writable and success fields have a
public projection unless otherwise noted. A document projection retains
the original JSON for inspection. For most operations the executor gets
`UnexpectedStatus` for non-success statuses and owns the delivered error
body. Me, session and experimental web additionally decode the listed
error statuses with the established redacted local error contract. Statuses
below describe handler branches, plus forwarded statuses where applicable,
independently of Gin middleware.

| Native method and path | Request fields | Status and response fields | Public prepared operation at the review base |
| --- | --- | --- | --- |
| `HEAD /` | — | 200, no wire body | `prepareRootHead` |
| `GET /` | — | 200, plain text `Ollama is running` | `prepareRoot` |
| `HEAD /api/version` | — | 200, no wire body | `prepareVersionHead` |
| `GET /api/version` | — | 200, `version` | `prepareVersion` |
| `GET /api/status` | — | 200, `cloud` with `disabled`, `source` | `prepareStatus` |
| `HEAD /api/tags` | — | 200 or list failure 500, no wire body | `prepareTagsHead` |
| `GET /api/tags` | — | 200, `models[]` with `name`, `model`, `remote_model`, `remote_host`, `modified_at`, `size`, `digest`, `details`, `capabilities`. 500 on list failure with JSON string `error` | `prepareTags` / `prepareTagsDiscovery`. `capabilities` and the extra detail fields below are retained in the document |
| `POST /api/show` | `model`, `runner` or `all_manifests`, `verbose`, `system`, `options`. Deprecated `name` alias excluded. Deprecated `template` has no local effect | 200 description or manifest aggregate below. 400/404/500 or a model-lookup status, with `error`. When cloud access is disabled, both the cloud cache branch and lookup of a remote-backed manifest return 403 with `error`. Explicit cloud proxying uses the [shared proxy statuses](#configured-server-cloud-proxy-statuses) and can forward provider statuses and bodies | `prepareShow` / `prepareShowDiscovery`; effective branch is request-bound |
| `GET /api/ps` | — | 200, `models[]` with `name`, `model`, `size`, `digest`, `details`, `expires_at`, `size_vram`, `context_length`, `runner` | `preparePS`. `runner` and extra detail fields are retained in the document |
| `POST /api/create` | `model`, `stream`, `quantize`, `draft_quantize`, `from`, `list`, `remote_host`, `files`, `draft_files`, `template`, `license`, `system`, `parameters`, `messages`, `renderer`, `parser`, `requires`, `capabilities`, `info`. Deprecated `name` and `quantization` excluded; nonempty `adapters` rejected upstream | 200 terminal JSON or NDJSON progress with a terminal success or error record. 400/500/503 JSON failures in single mode or before the first progress record in stream mode. Early 503 can come from MLX runtime validation | `prepareCreate` / `prepareCreateStream` |
| `POST /api/pull` | `model`, `runner`, `stream`, `insecure`. Deprecated `name` alias and unused `username`, `password` excluded. Handler passes `insecure` to registry options | 200 terminal JSON or NDJSON progress with a terminal success or error record. 400 JSON validation errors. 500 JSON worker errors in single mode or before the first progress record in stream mode | `preparePull` / `preparePullStream` |
| `POST /api/push` | `model`, `stream`, `insecure`. Deprecated `name` alias and unused `username`, `password` excluded | 200 terminal JSON or NDJSON progress with a terminal success or error record. 400 JSON validation errors. 500 JSON worker errors in single mode or before the first progress record in stream mode | `preparePush` / `preparePushStream` |
| `POST /api/copy` | `source`, `destination` | 200 JSON `status` with `success` or warning describing a narrowed copy. 400/404/500 with JSON string `error` | `prepareCopy`, also accepts empty 200 for older providers |
| `DELETE /api/delete` | `model`; deprecated `name` alias excluded | 200 empty; 400/404/500 JSON errors | `prepareDelete` |
| `HEAD /api/blobs/:digest` | `digest` path segment | 200 present or 404 absent, no wire body; 400/500 also bodyless | `prepareBlobHead` |
| `POST /api/blobs/:digest` | `digest` path segment and raw blob | 200 already present or 201 created, both empty. 400/500 JSON errors | `prepareBlobUpload` |
| `POST /api/generate` | Inference fields and branch details below | 200 JSON or NDJSON. 400/404/499/500/503, or model/runner status errors. The remote-backed model branch returns 403 with `error` when cloud access is disabled. Explicit cloud proxying uses the [shared proxy statuses](#configured-server-cloud-proxy-statuses) and can forward provider statuses and bodies | `prepareGenerate` / `prepareGenerateStream` |
| `POST /api/chat` | Inference fields and branch details below | 200 JSON or NDJSON. 400/404/499/500/503, or model/runner status errors. The remote-backed model branch returns 403 with `error` when cloud access is disabled. Explicit cloud proxying uses the [shared proxy statuses](#configured-server-cloud-proxy-statuses) and can forward provider statuses and bodies | `prepareChat` / `prepareChatStream` |
| `POST /api/embed` | `model`, `input`, `keep_alive`, `truncate`, `dimensions`, `options`. Missing selector `runner`; effective input forms below | 200, `model`, `embeddings`, `total_duration`, `load_duration`, `prompt_eval_count`. Load-only gives empty `embeddings` without metrics. Local 400/404/413/499/500/503 and runner status errors have `error`. Explicit cloud proxying uses the [shared proxy statuses](#configured-server-cloud-proxy-statuses) and can forward provider statuses and bodies | `prepareEmbed` with per-item count and consistent nonempty width |
| `POST /api/embeddings` | `model`, `runner`, `prompt`, `keep_alive`, `options` | 200, `embedding` (float64, empty for an empty prompt). Local 400/404/499/500/503 have `error`. Explicit cloud proxying uses the [shared proxy statuses](#configured-server-cloud-proxy-statuses) and can forward provider statuses and bodies | `prepareLegacyEmbeddings` |
| `POST /v1/systemone` | `model`, `state`, `images`, `questions`, `keep_alive`. Missing local selector `runner`; local validation rejects `videos`. Structured state and question fields below | 200, `model`, `answers` in submitted question order, `usage`; scorer branch can emit `prompt_eval_cached_count` (unprojected). Score legends can contain JSON values or rendered strings. Local 400/404/413/499/500/503 and runner status errors have `error`. Passthrough can return 400 with `error` for decompression setup, body read or model rewrite failures. Explicit cloud proxying uses the [shared proxy statuses](#configured-server-cloud-proxy-statuses) and can forward provider statuses and bodies | `prepareSystemOne` binds answers to request, uses string score criteria and legends, and lists answers by sorted name |
| `POST /api/me` | — | 200, `id`, `email`, `name`, `bio`, `avatarurl`, `firstname`, `lastname`, `plan` (blank upstream plan becomes `free`). 401 `error` and `signin_url`, 500/503 `error` | `prepareMe`, error details are redacted |
| `POST /api/signout` | — | 200 JSON `null`; 401/500 `error` | `prepareSignout` |
| `DELETE /api/user/keys/:encodedKey` | `encodedKey` path segment, ignored by the configured-server handler | Same as signout | `prepareDisconnect`, deprecated route |
| `GET /api/balance` | — | 200 balance document below. See [shared proxy statuses](#configured-server-cloud-proxy-statuses). Provider statuses and bodies can be forwarded | `prepareBalance` |
| `GET /api/usage` | Query `range`, `scope`, `group_by` | 200 usage document below. See [shared proxy statuses](#configured-server-cloud-proxy-statuses). Provider statuses and bodies can be forwarded | `prepareUsage` |
| `POST /api/experimental/web_search` | `query`, `max_results` | 200 `results[]` with `title`, `url`, `content`. 400 with `error` on body read failure or missing body. See [shared proxy statuses](#configured-server-cloud-proxy-statuses). Provider statuses and bodies can be forwarded, including 429 | `prepareWebSearchExperimental` |
| `POST /api/experimental/web_fetch` | `url` | 200 `title`, `content`, `links`. 400 with `error` on body read failure or missing body. See [shared proxy statuses](#configured-server-cloud-proxy-statuses). Provider statuses and bodies can be forwarded, including 429 | `prepareWebFetchExperimental` |
| `GET /api/experimental/model-recommendations` | — | 200 `recommendations[]` with `model`, `description`, `context_length`, `max_output_tokens`, `vram_bytes`, `required_plan`, `thinking` (`values`, `default`). Go also declares `mappings` (map to `model`, `required_plan`); the configured-server handler never emits it | `prepareModelRecommendations`, tolerates unsupported thinking metadata |

| Direct-cloud web target | Request fields | Status and response fields | Public prepared operation |
| --- | --- | --- | --- |
| `POST /api/web_search` | `query`, `max_results` | 200 `results[]` with `title`, `url`, `content`; hosted failure statuses | `prepareWebSearch`, direct cloud |
| `POST /api/web_fetch` | `url` | 200 `title`, `content`, `links`; hosted failure statuses | `prepareWebFetch`, direct cloud |

[Tags and Copy handlers](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L2163-L2220).

The configured server also emits 403 in the Show cache and remote-backed
manifest lookup paths and in the remote-backed Generate and Chat handlers.
[Show cloud cache branch](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L1789-L1796),
[Show remote-backed manifest lookup](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L1888-L1899),
[Show error writer](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/show_manifest.go#L19-L33),
[remote-backed Generate branch](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L383-L387),
[remote-backed Chat branch](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L3137-L3141).

### Configured-server cloud proxy statuses

| Generated status | JSON body fields | Condition |
| --- | --- | --- |
| 401 | `error`, optional `signin_url` | Request signing fails. The URL is included when the proxy obtains it |
| 403 | `error` | Cloud access is disabled |
| 500 | `error` | The proxy cannot parse its base URL or construct the outbound request. The JSON proxy wrapper can also fail while encoding the request |
| 502 | `error` | The outbound HTTP call fails |

When the provider sends a reply, the proxy forwards its status and body.
The provider defines the JSON fields of forwarded errors.
[Proxy construction and forwarding](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/cloud_proxy.go#L159-L259),
[proxy authentication error](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/cloud_proxy.go#L389-L405),
[System One passthrough](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/cloud_proxy.go#L74-L135).

### Inference fields and variants

| Wire fields | Actual pinned behavior and review-base coverage |
| --- | --- |
| Both requests: `model`, `stream`, `format`, `keep_alive`, `options`, `think`, `logprobs`, `top_logprobs` | Writable. Options maps include `num_keep`, `seed`, `num_predict`, `top_k`, `top_p`, `min_p`, `typical_p` (deprecated, accepted per request), `repeat_last_n`, `temperature`, `repeat_penalty`, `presence_penalty`, `frequency_penalty`, `stop`, `num_ctx`, `num_batch`, `num_gpu`, `main_gpu`, `use_mmap`, `num_thread`, `draft_num_predict`. The JSON object preserves options without enumerating them in Haskell |
| Both requests: `runner`, `truncate`, `shift` | Missing writable controls. The handler normalizes runner and uses it for local manifest selection; explicit cloud references and remote-backed Generate/Chat clear it. `truncate` controls prompt fitting and `shift` controls context shifting. Both use server defaults on omission; renderer/runner branches can override or constrain them |
| Generate: `prompt`, `suffix`, `system`, `raw`, `images`, `template`, `context` | The base writes the first five. Native Generate adds a nonempty Go-template override and the deprecated continuation vector. An omitted `context` and an explicit `[]` remain distinct. The server detokenizes a supplied context before formatting and rejects a nonempty template/system or nonempty context in raw mode |
| Chat: `messages[]` with `role`, `content`, `thinking`, `images`, `tool_calls`, `tool_name`, `tool_call_id` | Writable. `tool_calls[]` use `id`, `function` with `index`, `name`, `arguments`. Arguments retain their checked object bytes |
| Chat: omitted `tools` and `tools: []` | The base omits `tools` for an empty list. Native Chat in both modes preserves explicit `[]` and uses the base behavior when the replacement is `Nothing`. In the general Go chat-template path, `{{ json .Tools }}` renders `null` for omitted `tools` and `[]` for an explicit empty array |
| Chat: `tools[]` with `type`, `items`, `function` | Function definitions expose `function.name`, `description`, `parameters`, including `type`, `$defs`, `items`, `required`, `properties`, extra schema keywords and recursive `anyOf`, `type`, `items`, `description`, `enum`, `properties`, `required`. The base emits outer `type: "function"`, requires a nonempty function name and omits outer `items`. Native Chat accepts both outer fields through `NativeToolDefinition` and can omit `function` or supply a `NativeToolFunction` with optional members, including an explicit empty name. The general Go chat-template path passes through both outer fields on individual `.Tools` entries and sees an empty name when `function` or its name is omitted. The Inkling2 renderer also uses the type string |
| Both: `_debug_render_only` / `_debug_info` | Internal diagnostics, executable locally after scheduling and prompt construction. Returns JSON regardless of requested streaming, with `done:false`, `_debug_info.rendered_template`, and optional `_debug_info.image_count`. Empty load/unload branches return earlier. These diagnostics are separate from the generation completion contract |
| Both replies: `model`, `created_at`, `done`, `done_reason`, `total_duration`, `load_duration`, `prompt_eval_count`, `prompt_eval_cached_count`, `prompt_eval_duration`, `eval_count`, `eval_duration` | Completion metadata is typed. Local empty requests can emit terminal JSON `load`/`unload` even with `stream:true`. Single aggregation retains the terminal record and joins textual deltas; streaming preserves individual deltas |
| Both replies: `remote_model`, `remote_host`, `logprobs` | Remote-provider metadata is emitted by the remote-backed branches and lost by the base inference decoder. `logprobs[]` exposes `token`, `logprob`, `bytes` and nested alternatives with the same token fields under `top_logprobs` when requested |
| Generate reply: `response`, `thinking`, `tool_calls`, `context` | Text, thinking and tool calls are typed. `NativeGenerateFinal` also exposes the deprecated context token vector when present. Local generation emits it on nonraw completion when tokens are present |
| Chat reply: `message` | Same Go Message shape as the request; role, content, thinking, calls and result references are typed. Images are request-side data for the pinned local completion branches |
| Local inference failures: `error` | Before the first stream record, the writer sends an HTTP error status and a JSON object with `error`. After progress, it sends only `error` as the final NDJSON record of the HTTP 200 response. Single mode sends an HTTP error status and a JSON object with `error`. Prepared inference reports the in-band message and leaves HTTP failures to the executor |
| Remote-backed Chat and Generate failures: `StatusCode`, `Status`, `error` or `error`, `signin_url` | The handlers serialize Go `StatusError` with the remote HTTP code, status text and error message. The sign-in branch sends a plain error with `signin_url`. Explicit cloud proxy branches may forward provider bodies |

[Go inference, message, schema and metrics fields](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/api/types.go#L65-L722),
[Generate response](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/api/types.go#L1127-L1160),
[Chat prompt rendering](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/prompt.go#L146-L167),
[Go chat-template execution](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/template/template.go#L272-L281),
[Go chat-template JSON helper](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/template/template.go#L120-L124),
[Tool fields passed to templates](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/template/template.go#L458-L481),
[Generate handler and writer](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L308-L896),
[Chat handler and writers](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L2883-L3590),
[local stream writer](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L2635-L2664),
[Go status error fields](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/api/types.go#L25-L30),
[Inkling2 tool rendering](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/model/renderers/inkling2.go#L68-L102),
[proxy error and forwarding branches](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/cloud_proxy.go#L176-L279).

### Nested fields and remaining branch evidence

- `details` contains `parent_model`, `format`, `family`, `families`,
  `parameter_size`, `quantization_level`, `context_length`,
  `embedding_length`, `runner`. Show has typed fields for all nine. Tags
  and PS retain extra details in the reply; the pinned PS handler emits
  the runner and context length on each model row. Show descriptions
  contain `thinking` (`values`, `default`), `license`, `modelfile`,
  `parameters`, `template`, `system`, `renderer`, `parser`,
  `template_source`, `details`, `messages[]` (the Chat message shape),
  `remote_model`, `remote_host`, `model_info`, `projector_info`,
  `tensors[]` (`name`, `type`, `shape`), `capabilities`, `voices`,
  `manifests[]` (`digest`, `runner`, `format`, `selected`), `modified_at`,
  and `requires`. All-manifests returns top-level `license` and
  `manifests[]` of descriptions with a per-entry `runner`. Explicit cloud
  references clear both selectors and return a description, including
  when the server serves its cached cloud description.
  [Go discovery fields](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/api/types.go#L910-L1089),
  [model details and tensor types](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/api/types.go#L1162-L1198),
  [model and blob handlers](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L1719-L2271),
  [tag catalogue rows](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/model_list.go#L173-L226),
  [show aggregate](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/show_manifest.go),
  [PS handler](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L2823-L2880).
- Create/pull/push share `status`, `digest`, `total`, `completed` and
  terminate successfully with `status:"success"`. Progress can include
  warning text, including when a manifest list narrows. If the worker
  fails before the first record, the stream writer sends an HTTP error
  status and `{"error":...}`. Create can return 503 when MLX runtime
  validation fails at this stage. Pull and Push use the writer's default
  500 for early worker errors. After progress, it writes only `error`
  in the final HTTP 200 NDJSON record. At `stream:false` the server sends
  the last progress record on success or an HTTP error status and
  `{"error":...}` on failure. All progress fields and the warning/success
  distinction are already expressible. The executor owns non-200 bodies.
  The 200 stream decoder exposes the provider message.
  [Go lifecycle fields](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/api/types.go#L831-L907),
  [transfers and progress fields](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/api/types.go#L972-L1009),
  [create branches](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/create.go#L70-L335),
  [MLX validation before progress](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/create/pipeline.go#L84-L104),
  [Create worker status mapping](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/create.go#L399-L412),
  [manifest list worker](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/create.go#L947-L989),
  [transfer handlers](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L1496-L1618),
  [lifecycle stream writers](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L2608-L2664).
- Modern embed's scalar, mixed batch and zero-item cases are described in
  the embedding profile above. Omission, null, empty string and empty
  array normalize to the same local zero-item case. Only the empty array
  is needed to request that behavior. Explicit cloud references clear
  `runner` and proxy before local parsing. Vectors are Go float32 on the
  server and wire decimals in Haskell, without a second rounding step.
  Legacy embed returns float64 and handles empty prompt, including a
  zero-length vector. It also clears `runner` on explicit cloud references.
  [Go embedding fields](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/api/types.go#L767-L829),
  [embedding handlers](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L1098-L1494).
- System One question objects have `type`, `instructions` and
  `criteria`. Choice criteria map nonblank names to JSON descriptions.
  Noul criteria optionally map `true` and `false` to JSON descriptions.
  Kev, Clef and PPLX render these descriptions. Score criteria are ordered
  JSON values for Clef, Kev and PPLX. Clef returns the submitted JSON values
  in the legend. Kev returns rendered strings, including an empty string for
  a null criterion. D3 and AutoTrust accept ordinary
  string score criteria with `instructions` omitted. D3 accepts 2–10
  levels and AutoTrust requires exactly six. Kev accepts JSON string,
  object, array, Boolean, number and null `state`, and renders JSON
  `instructions` when supplied.
  The base encodes structured state as a string and requires string
  instructions. The standard local limit and the base score codec use
  2–10 score levels. Kev has its own criteria parser with a 1–255 option
  bound. The opt-in builder preserves choice, noul and score criteria as
  submitted, accepts one-option choices and supports 1–255 JSON score
  levels. The server applies the selected renderer's limits, including
  the D3 choice minimum. Answers expose
  `type`, `noul` or `choice`/`probabilities`/`confidence` or
  `score`/`legend`/`probabilities`/`confidence`; usage exposes
  `input_tokens` and `output_tokens`. The GGUF handler forwards raw
  state and questions to its runner and wraps its answers and usage.
  The scorer path can return the additional cached count. Kev rounds each
  probability independently to four decimal places. For distributions of
  up to 255 probabilities that are all multiples of `0.0001`, the opt-in
  decoder allows `0.00005` per alternative when it exceeds the fixed
  `0.0001` tolerance. The Strands scorer sums weighted probabilities in
  float64 and can round a score above the scale endpoint. The opt-in
  decoder allows a small upper-endpoint rounding margin and preserves
  the returned score. Legend and probability keys must match the submitted
  scale indices. For string-only scales, the decoder accepts the submitted
  ordered labels or their Go-trimmed form. `NativeScoreAnswer` exposes the
  received legend values in scale order. The explicit-cloud
  middleware rewrites the model name in the raw payload and leaves other
  fields to the hosted endpoint.
  [Go decision types](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/api/types.go#L726-L765),
  [request validation and scoring](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/decision/systemone.go),
  [Kev state and scalar rendering](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/decision/kev.go#L137-L235),
  [Kev request and criteria](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/decision/kev.go#L17-L135),
  [Clef criteria](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/decision/clef.go#L89-L136),
  [Clef JSON legend test](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/decision/clef_test.go#L106-L149),
  [PPLX criteria](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/decision/pplx.go#L105-L135),
  [Kev rendered score label test](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/decision/kev_test.go#L15-L60),
  [Kev null state test](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/decision/kev_test.go#L60-L73),
  [Kev rounding](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/decision/kev.go#L238),
  [float64 score calculation](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/decision/systemone.go#L323-L337),
  [Strands label trimming](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/decision/strands.go#L54-L65),
  [legend serialization](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/decision/systemone.go#L350-L359),
  [D3 and AutoTrust criteria](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/decision/d3.go#L12-L91),
  [D3 and AutoTrust scores with omitted instructions](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/decision/autotrust_decision_test.go#L45-L68),
  [decision reply definitions](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/decision/types.go),
  [local decision runner branches](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L899-L1096),
  [cloud passthrough](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/cloud_proxy.go#L71-L136).
- `keep_alive` shares Go's duration decoder across inference, embedding
  and decision requests. The wire forms are a Go duration string or
  numeric seconds. Negative durations keep a model resident and zero
  requests immediate unload. The prepared inference and embedding types
  encode duration strings plus numeric zero and minus one. System One
  also exposes integer seconds through its existing keep-alive codec.
  [Duration decoder](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/api/types.go#L1387-L1427).
- Balance and usage proxy the hosted response and have no Go success
  structs in this pin. The Haskell hosted balance projection covers
  `included.balance_usd`, `included.allowance_usd`, `included.period`
  (`from`, `until`), legacy `included.session`/`included.weekly`
  (`remaining_percent`, `resets_at`), and `purchased.balance_usd`.
  Usage projects `range`, `scope`, `granularity`, `group_by`,
  `from`, `until`, `totals`, `buckets[]`. Summaries have
  `request_count`, `usage_usd`, `input_tokens`, `cached_input_tokens`,
  `output_tokens`; grouped summaries also have `groups[]` with
  `model` and the same metrics, plus `remainder`. Buckets add
  `from`, `until`, `partial`. Experimental web uses the same search
  and fetch schemas as the hosted target. `signin_url` belongs to the
  provider error envelope and is deliberately absent from redacted local
  errors. The recommendations cache ingests a Go response envelope and
  serves only its recommendation list.
  [configured account/web handlers](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L2684-L2821),
  [web and discovery Go fields](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/api/types.go#L1012-L1125),
  [recommendations handler](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L2464-L2478),
  [recommendation cache](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/model_recommendations.go),
  [hosted balance](https://docs.ollama.com/api/balance),
  [hosted usage](https://docs.ollama.com/api/cloud-usage).

### Opt-in additions and completeness

| Inventory gap | Prepared coverage |
| --- | --- |
| Chat and Generate runner selection and context controls | `prepareNativeChat`, `prepareNativeChatStream`, `prepareNativeGenerate` and `prepareNativeGenerateStream` write `runner`, `truncate` and `shift` when supplied. Generate accepts the optional `template` override |
| Chat tool fields and explicit empty arrays | Both Native Chat operations accept optional tool declarations with caller-supplied `type` and JSON `items` for model templates and encode even an empty supplied list |
| Generate continuation | Both Native Generate operations accept deprecated `context` and project the terminal vector for reuse in a follow-up |
| Inference identity and remote origin | The opt-in operations project `model`, `created_at`, `remote_model` and `remote_host` on single, progress and terminal results |
| Modern Embed runner selection | `prepareEmbedWithRunner` shares the local input profile and vector checks |
| Tags capabilities and details, PS runner | `prepareNativeTags` and `prepareNativePS` expose the additional fields and keep the original reply bytes |
| System One runner, JSON input and legends, answer order and cached token count | `nativeSystemOneRequest` preserves checked JSON state and question bytes, including scalar state, optional JSON instructions and JSON-valued choice, noul and score criteria. `prepareNativeSystemOne` sends the selector, returns typed answers in submitted question order, exposes JSON score legends in scale order and projects `prompt_eval_cached_count`. The legacy operation uses string score criteria and legends and lists answers by sorted name |
| Failure envelope metadata | `decodeNativeError` interprets `error`, optional `signin_url` and remote `StatusCode` and `Status` from the original wire bytes. The executor reads the HTTP response status separately |

The prepared operations cover all 29 configured-server native routes. The field inventory
records the remaining boundaries on a pinned native completeness claim.
`_debug_render_only` is a diagnostic control with its own reply shape.
The opt-in System One decoder binds replies to question types, choice
keys and score scale indices. Go declarations for recommendation `mappings`,
Create `adapters` and System One `videos` are listed with their effective
handler behavior above. This audit supports statements about the pinned
native surface. Release-level completeness is gated on independent
review and the hosted CI checks for the reviewed and merged revisions.

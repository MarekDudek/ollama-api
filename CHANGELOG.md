# Development changelog

These versions record development history before the first Hackage upload.

## 0.1.2.0

- Audited the 29-route native v0.40.19 profile. Added opt-in runner
  selection, inference controls and metadata, Chat template tool fields,
  deprecated Generate continuation, enriched inventory and decision
  results, and decoding of native error envelopes.
- Added `prepareLegacyEmbeddings` for `POST /api/embeddings`, with one
  required string prompt and a typed double-precision vector.
- Added six prepared local account, session and experimental operations,
  including the legacy signout alias and typed model recommendations.
- Added prepared configured-server readiness and status for `HEAD /`,
  `GET /`, `HEAD /api/version`, `HEAD /api/tags` and `GET /api/status`.
- Added opt-in `prepareTagsDiscovery` and `prepareShowDiscovery` for
  best-effort catalogues, with full unsigned 64-bit sizes and explicit
  field states for remote markers and capabilities.
- Adopted the MIT licence and individual author and maintainer metadata.
- Added prepared discovery and lifecycle operations for catalog, model
  details, running models, version, create, pull, push, copy and delete.
- Added prepared System One, account usage and balance, and web search and
  fetch. Reused the request views and framer from 0.1.1.0.
- Added reader documentation and a compiled offline example to the checked
  source distribution.

## 0.1.1.0

- Introduced the pure `Ollama.Native.Contracts`, `Ollama.Native.Operations`
  and `Ollama.Native.Framing` modules for prepared Chat and Generate, embedding,
  and blob discovery and upload metadata.

## 0.1.0.0

- Established the standalone wire-contract baseline. The legacy modules
  preserve exact request bytes, response decoding and error precedence.

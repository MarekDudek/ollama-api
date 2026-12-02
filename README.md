# ollama-api

`ollama-api` is a Haskell library for native Ollama request encoding and
response interpretation. Prepare a request to inspect its method, path,
destination, identity and exact body bytes, then apply the status and
response view paired with that request. Applications supply HTTP transport,
credentials, streaming reads, file access and resource management.

Development version 0.1.2.0 by Marek Dudek, licensed under the [MIT licence](LICENSE).
This version has not yet been published to Hackage.

- `Ollama.Native.Contracts` provides typed inputs, smart constructors, result
  types and protocol errors.
- `Ollama.Native.Operations` prepares single, streaming and blob-upload
  operations and exposes their request and response views.
- `Ollama.Native.Framing` splits NDJSON one record at a time with a caller-set
  byte limit.

The tested toolchain is GHC 9.10.3 with Haddock from that compiler, Stack
3.11.1 with bundled Hpack 0.39.6, LTS 24.67 and cabal-install 3.16.1.0.

## Minimal offline example

Save this as `Main.hs` in a temporary directory with `ollama-api` available
to your build. It inspects a prepared request and interprets a synthetic
`GET /api/version` reply. The real response status belongs in the same
position as `receivedStatus`.

```haskell
{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import Ollama.Native.Contracts (ServerVersion (..), replyValue)
import Ollama.Native.Operations
  ( interpretBody, prepareVersion, requestMethod, requestPath
  , singleRequest, singleResponse
  )
import System.Exit (die)

main :: IO ()
main = do
  let (headFields, body) = singleRequest prepareVersion
      receivedStatus = 200
      receivedBody = "{\"version\":\"0.1.2\"}"
  print (requestMethod headFields, requestPath headFields, body)
  case singleResponse prepareVersion receivedStatus of
    Left status -> die ("HTTP status: " ++ show status)
    Right rule -> case interpretBody rule receivedBody of
      Left problem -> die ("Response: " ++ show problem)
      Right reply -> case replyValue reply of
        ServerVersion version -> print version
```

## Try the shipped example

From an extracted source archive, use GHC 9.10.3 and cabal-install 3.16.1.0.
Cabal needs access to the dependencies in the package manifest on the first
build. The executable reads only the supplied fixtures.

```sh
cabal build lib:ollama-api
cabal exec -- ghc -i -hide-all-packages \
  -package base -package bytestring -package text -package ollama-api-0.1.2.0 \
  -outputdir dist-newstyle/offline-example -o dist-newstyle/ollama-offline \
  examples/Offline.hs
./dist-newstyle/ollama-offline
```

The [example source](examples/Offline.hs) checks that streamed Chat appends
the terminal delta once, stops before trailing bytes, and reports premature
EOF when only a progress record arrives. It also interprets a typed single
version result. See the [prepared operations guide](docs/prepared-operations.md)
for body rules and streaming semantics, the [coverage profile](docs/native-coverage.md)
for the pinned server and hosted qualifications, and the
[development changelog](CHANGELOG.md) for version history.

For maintenance enquiries, contact [Marek Dudek](mailto:marek.dudek@gmail.com).

## Development

From a Git checkout, use the pinned toolchain listed above:

```sh
stack --system-ghc --lock-file error-on-write setup
stack --system-ghc --lock-file error-on-write test --ghc-options="-Wall -Wcompat -Werror"
```

Run the complete package verification with:

```sh
TMPDIR=/var/tmp bash ci/verify.sh
```

The verifier checks the source distribution, strict tests, installed library
imports, offline consumer and example, and generated Haddock documentation.
Its temporary build directory is removed on exit. Choose a disk-backed
`TMPDIR` with sufficient space for a second package build. The `ci/` scripts
are available in a Git checkout and are not part of the source archive.

The compatibility checksum file `ci/legacy-0.1.2.0.sha256` records the legacy
modules and regression suite at the initial public version. Review intentional
changes to that baseline together with their compatibility consequences.
The Chat and Embed checksums include a reviewed metadata-only exception from
the [original baseline at `db2146e`](https://github.com/MarekDudek/ollama-api/blob/db2146e713229e2f7b31fa1f20c31425c6d04ed4/ci/legacy-0.1.2.0.sha256).
Chat exports `chatEndpoint` and projects its existing accessors from it.
Embed exports `legacyEmbeddingsEndpoint` for `/api/embeddings`. Both modules
retain their existing public signatures and codec implementations.

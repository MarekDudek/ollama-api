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

## Verified compiler compatibility

The minimum verified compiler on Linux x86-64 is GHC 9.2.8. The locked plans use LTS 24.67,
Aeson 2.2.5.1, Hspec 2.11.18 and QuickCheck 2.15.0.1. Each row uses its
own GHC and Haddock, Stack 3.11.1 with Hpack 0.39.6, and cabal-install 3.16.1.0.

| GHC | `base` | `bytestring` | `text` | `time` | Library build | Both strict test suites | Distribution and consumer |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 9.2.8 | 4.16.4.0 | 0.12.2.0 | 2.1.3 | 1.12.2 | Pass | Pass | Pass |
| 9.4.8 | 4.17.2.1 | 0.12.2.0 | 2.1.3 | 1.12.2 | Pass | Pass | Pass |
| 9.6.7 | 4.18.3.0 | 0.12.2.0 | 2.1.3 | 1.12.2 | Pass | Pass | Pass |
| 9.8.4 | 4.19.2.0 | 0.12.1.0 | 2.1.1 | 1.12.2 | Pass | Pass | Pass |
| 9.10.3 | 4.20.2.0 | 0.12.2.0 | 2.1.3 | 1.12.2 | Pass | Pass | Pass |
| 9.12.4 | 4.21.2.0 | 0.12.2.0 | 2.1.4 | 1.14 | Pass | Pass | Pass |

The distribution checks include archive contents, `cabal check`, Haddock,
and tests, an example and a consumer built from an independent extraction.
They also check the installed package's exports, hidden modules and opaque
constructors. The tests cover exact JSON bytes and numeric tokens, malformed
input and error precedence, and NDJSON framing, completion and EOF.

The 9.10.3 plan uses the top-level Stack lock. The profiles in `ci/stack`
select the other compiler versions and pin dependency replacements. The
older compilers use newer `bytestring` and `text` where their bundled
versions fall below the existing bounds. The profile locks track affected
boot-package dependencies as well as these libraries.

GHC 9.2.8 also uses `time` 1.12.2 and `th-compat` 0.1.3. The latter provides
the Template Haskell helpers `network-uri` uses. Newer `th-compat` releases
pull `directory` into the runtime dependency tree on GHC 9.2.8, which the
package audit rejects. For a Cabal project on GHC 9.2.8, use
`constraints: th-compat == 0.1.3` to reproduce that dependency choice.

The optional local GHC 9.14.2 trial passed the same checks with `base` 4.22.1.0,
`bytestring` 0.12.2.0, `text` 2.1.4 and `time` 1.15. Its lock selects newer
`tagged` and `unordered-containers` versions that accommodate the compiler's
bundled `template-haskell`. The trial is outside the release CI matrix.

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

From a Git checkout, the default development compiler is GHC 9.10.3.

```sh
stack --system-ghc --lock-file error-on-write setup
stack --system-ghc --lock-file error-on-write test --ghc-options="-Wall -Wcompat -Werror"
```

Run the complete package verification with the default compiler.

```sh
TMPDIR=/var/tmp bash ci/verify.sh
```

For another matrix entry, put that compiler and its Haddock first on `PATH`
and point the import-policy check at the 9.10.3 toolchain. The policy checker
uses GHC's parser API and shares its pinned compiler across the matrix.

```sh
TMPDIR=/var/tmp OLLAMA_VERIFY_POLICY_GHC_BIN=/path/to/ghc-9.10.3/bin \
  bash ci/verify.sh 9.4.8
```

Set `OLLAMA_VERIFY_SDIST` to the absolute path of a single source archive to
replay that exact archive across compilers. Each run also builds a fresh
archive and compares its files against the checkout. The verifier removes its
scratch directory on exit. Use a disk-backed `TMPDIR` with room for a second
package build and a separate `STACK_ROOT` per compiler for concurrent runs.
The `ci/` scripts are available from the Git checkout.

Some GHC 9.4.8 binary distributions configure `hsc2hs` for GNU gold. Use a
toolchain with that linker installed or configure the distribution for the
host's linker.

The compatibility checksum file `ci/legacy-0.1.2.0.sha256` records the legacy
modules and regression suite at the initial public version. Review intentional
changes to that baseline together with their compatibility consequences.
The Chat and Embed checksums include a reviewed metadata-only exception from
the [original baseline at `db2146e`](https://github.com/black-belt-badger/ollama-api/blob/db2146e713229e2f7b31fa1f20c31425c6d04ed4/ci/legacy-0.1.2.0.sha256).
Chat exports `chatEndpoint` and projects its existing accessors from it.
Embed exports `legacyEmbeddingsEndpoint` for `/api/embeddings`. Both modules
retain their existing public signatures and codec implementations. The
System One checksum reflects the import of `foldl'` from `Data.Foldable`,
which is available on the older compilers.

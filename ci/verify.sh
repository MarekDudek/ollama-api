#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
cd "$root"
export GHC_ENVIRONMENT=-
unset GHC_PACKAGE_PATH STACK_YAML

compiler=${1:-9.10.3}
if (($# > 1)) || [[ ! $compiler =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  printf 'Usage: %s [GHC_VERSION]\n' "$0" >&2
  exit 2
fi
project="$root/stack.yaml"
package_path=.
if [[ $compiler != 9.10.3 ]]; then
  project="$root/ci/stack/$compiler.yaml"
  package_path=../..
fi
if [[ ! -f $project || ! -f $project.lock ]]; then
  printf 'No locked Stack project for GHC %s\n' "$compiler" >&2
  exit 2
fi

stack_cmd=(stack --system-ghc --no-install-ghc --lock-file error-on-write)
strict=(--ghc-options="-Wall -Wcompat -Werror")
package=ollama-api-0.1.2.0

[[ $(stack --numeric-version) == 3.11.1 ]]
[[ $(cabal --numeric-version) == 3.16.1.0 ]]
[[ $(ghc --numeric-version) == "$compiler" ]]

# The import policy uses GHC's parser API, independently of the compiler
# whose library, tests and installed package are being verified below.
policy_path=$PATH
if [[ -n ${OLLAMA_VERIFY_POLICY_GHC_BIN:-} ]]; then
  policy_path="$OLLAMA_VERIFY_POLICY_GHC_BIN:$policy_path"
fi
[[ $(PATH="$policy_path" ghc --numeric-version) == 9.10.3 ]]
PATH="$policy_path" python3 ci/check-package.py source "$root"

# Reuse the locked settings in staging and in the external project. Refuse
# files whose packages block is no longer the final two lines.
[[ $(tail -n 2 "$project") == $'packages:\n  - '"$package_path" ]]
project_settings=$(head -n -2 "$project")
supplied_archive=${OLLAMA_VERIFY_SDIST:-}
if [[ -n $supplied_archive ]]; then
  supplied_archive=$(realpath -e -- "$supplied_archive")
fi

work_parent=$(cd -- "${OLLAMA_VERIFY_TMPDIR:-${RUNNER_TEMP:-${TMPDIR:-/tmp}}}" && pwd -P)
work=$(mktemp -d "$work_parent/ollama-api.verify.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
export TMPDIR="$work"
printf 'Verification files in %s\n' "$work"
mkdir "$work/staging" "$work/external"

PATH="$policy_path" python3 ci/check-package.py imports ci/import-fixtures/PureLayout.hs
while IFS='|' read -r fixture diagnostic; do
  log="$work/import-$fixture.log"
  if PATH="$policy_path" python3 ci/check-package.py imports "ci/import-fixtures/$fixture.hs" > "$log" 2>&1; then
    printf 'Import policy unexpectedly accepted %s\n' "$fixture" >&2
    exit 1
  fi
  if ! grep -Fq -- "$diagnostic" "$log"; then
    cat "$log" >&2
    exit 1
  fi
done <<'IMPORT_FIXTURES'
SameLineClock|import GHC.Clock: module is outside the pure import allowlist
CommentedConcurrent|import Control.Concurrent: module is outside the pure import allowlist
PreludeReadLn|import Prelude: name is outside the pure import allowlist: readLn
HidingPrelude|import Prelude: expected an explicit import list
ExternalWildcard|import Prelude: name is outside the pure import allowlist: Maybe(..)
IMPORT_FIXTURES
printf 'Verified one allowed and five rejected import-policy fixtures\n'

# Fresh Hpack output and sdist are generated using only the package inputs.
cp -R -- LICENSE package.yaml README.md CHANGELOG.md \
  src test examples "$work/staging"
printf '%s\npackages:\n  - .\n' "$project_settings" > "$work/staging/stack.yaml"
cp -- "$project.lock" "$work/staging/stack.yaml.lock"
mkdir "$work/staging/docs"
cp -- docs/native-coverage.md docs/prepared-operations.md "$work/staging/docs/"
(cd "$work/staging" && "${stack_cmd[@]}" sdist --tar-dir "$work")
cmp -- ollama-api.cabal "$work/staging/ollama-api.cabal"
archive="$work/$package.tar.gz"
python3 ci/check-package.py archive "$root" "$archive"
if [[ -n $supplied_archive ]]; then
  # Validate the private copy that the external build will extract.
  archive="$work/supplied-$package.tar.gz"
  cp -- "$supplied_archive" "$archive"
  python3 ci/check-package.py archive "$root" "$archive"
fi
sha256sum -- "$archive"

"${stack_cmd[@]}" --stack-yaml "$project" test --run-tests --rerun-tests ollama-api "${strict[@]}"

# Use a fresh project and package database. The only library inputs are from the sdist.
cd "$work/external"
tar -xzf "$archive"
python3 "$root/ci/check-package.py" doc-links "$PWD/$package"
(cd "$package" && cabal check 2>&1) | tee "$work/cabal-check.log"
[[ $(cat "$work/cabal-check.log") == 'No errors or warnings could be found in the package.' ]]

mkdir consumer probes
cp -- "$root/ci/consumer/Main.hs" consumer/
cp -- "$package/test/DiscoveryChecks.hs" consumer/
cp -- "$root/ci/consumer/consumer.cabal.in" consumer/ollama-api-consumer.cabal
cp -- "$project.lock" stack.yaml.lock
printf '%s\npackages:\n  - %s\n  - consumer\n' "$project_settings" "$package" > stack.yaml
"${stack_cmd[@]}" test --run-tests --rerun-tests ollama-api ollama-api-consumer "${strict[@]}"
"${stack_cmd[@]}" exec ollama-api-consumer

# Compile the shipped source as a downstream module, with only the installed
# package database and no lookup of library source files.
mkdir example-build
"${stack_cmd[@]}" exec ghc -- -i -hide-all-packages -Wall -Wcompat -Werror \
  -package base -package bytestring -package text -package "$package" \
  -outputdir example-build -o example-build/ollama-offline "$package/examples/Offline.hs"
example-build/ollama-offline

"${stack_cmd[@]}" haddock ollama-api:lib --no-haddock-deps "${strict[@]}"
doc_root="$package/$("${stack_cmd[@]}" path --dist-dir)/doc/html/ollama-api"
for page in Contracts Framing Operations; do
  test -s "$doc_root/Ollama-Native-$page.html"
done
grep -Fq 'href="Ollama-Native-Contracts.html' "$doc_root/Ollama-Native-Operations.html"
grep -Fq 'href="Ollama-Native-Contracts.html#v:finalMessage"' "$doc_root/Ollama-Native-Operations.html"
grep -Fq 'href="Ollama-Native-Framing.html' "$doc_root/Ollama-Native-Operations.html"
grep -Fq 'href="Ollama-Native-Operations.html' "$doc_root/Ollama-Native-Framing.html"
grep -Fq 'id="v:parseKeepAlive"' "$doc_root/Ollama-Native-Contracts.html"
grep -Fq 'id="v:questionDefinitions"' "$doc_root/Ollama-Native-Contracts.html"
grep -Fq 'is future design.' "$doc_root/Ollama-Native-Operations.html"
printf 'Verified generated Native Haddock pages, facade exports, cross-links and executor boundary\n'

install_root=$("${stack_cmd[@]}" path --local-install-root)
"${stack_cmd[@]}" exec ghc-pkg -- --no-user-package-db dump \
  > "$work/registration.txt"
python3 "$root/ci/check-package.py" registration "$work/registration.txt" "$install_root"

reject_legacy_prompt() {
  local fixture=$1 diagnostic=$2 detail=$3 log="probes/$1.log"
  if "${stack_cmd[@]}" exec ghc -- -fno-code -i -hide-all-packages -Wall -Wcompat -Werror \
      -Werror=missing-fields -package base -package "$package" \
      "$root/ci/consumer/$fixture.hs" > "$log" 2>&1; then
    printf 'Legacy prompt fixture unexpectedly compiled: %s\n' "$fixture" >&2
    return 1
  fi
  if ! grep -Eq -- "$diagnostic" "$log" || ! grep -Eq -- "$detail" "$log"; then
    cat "$log" >&2
    return 1
  fi
}

reject_legacy_prompt PromptMissing 'Werror=missing-fields' 'legacyEmbeddingsPrompt ::'
reject_legacy_prompt PromptNull "Couldn't match expected type .*Text" 'with actual type .*Maybe'
printf 'Verified that the packaged consumer rejects omitted and null legacy prompts\n'

reject_import() {
  local module=$1 member=$2 reason=$3 file="probes/${1}${2:+.$2}"
  printf 'module Probe where\nimport %s%s\n' "$module" "${member:+ ($member)}" > "$file.hs"
  if "${stack_cmd[@]}" exec ghc -- -fno-code -i -hide-all-packages \
      -package base -package "$package" "$file.hs" > "$file.log" 2>&1; then
    printf 'Import unexpectedly succeeded: %s %s\n' "$module" "$member" >&2
    return 1
  fi
  if ! grep -Fq -- "$module" "$file.log" || ! grep -Fq -- "$reason" "$file.log"; then
    cat "$file.log" >&2
    return 1
  fi
}

for internal in CheckedJSON ExactJSON JSONEndpoint NativeDecision NativeInference NativeModels; do
  reject_import "Ollama.Internal.$internal" "" "hidden module"
done

for helper in decodeChecked scanNumbers validateDocument valueRemainder; do
  reject_import Ollama.JSON "$helper" "does not export"
done

while read -r module type constructor; do
  reject_import "Ollama.$module" "$type($constructor)" "does not export"
done <<'OPAQUE'
BlobDigest BlobDigest BlobDigest
Delete DeleteRequest DeleteRequest
Embed EmbedRequest EmbedRequest
Endpoint JSONEndpoint JSONEndpoint
Endpoint CloudOrigin CloudOrigin
Image ImageRequest ImageRequest
JSON CheckedObject CheckedObject
Model Model Model
Native CreateConfig CreateConfig
Native.Contracts ChatInput ChatInput
Native.Contracts GenerateInput GenerateInput
Native.Contracts EmbedRequest EmbedRequest
Native.Contracts MediaItem MediaItem
Native.Contracts NativeSystemOneRequest NativeSystemOneRequest
Native.Contracts NonEmptyText NonEmptyText
Native.Framing Framer Framer
Native.Framing PositiveByteCount PositiveByteCount
Native.Operations PreparedSingle PreparedSingle
Native.Operations PreparedStream PreparedStream
Native.Operations PreparedUpload PreparedUpload
Native.Operations RequestHead RequestHead
Reply Reply Reply
SystemOne Questions Questions
SystemOne State State
SystemOne SystemOneKeepAlive Residency
SystemOne SystemOneKeepAlive KeepAliveSeconds
SystemOne Media Media
SystemOne SystemOneRequest SystemOneRequest
Web SearchRequest SearchRequest
Web FetchRequest FetchRequest
OPAQUE

printf 'Verified hidden imports and opaque constructors\n'
printf 'Verified the consumer built and ran from the checked source distribution\n'

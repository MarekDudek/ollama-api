"""Verify compatibility, current sources, the sdist, links, and package registration."""

import hashlib
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tarfile
from urllib.parse import unquote, urlsplit


VERSION = "0.1.2.0"
PACKAGE = f"ollama-api-{VERSION}"
CABAL = "ollama-api.cabal"
LEGACY_PUBLIC_MODULES = {
    f"Ollama.{name}"
    for name in (
        "Account BlobDigest Chat Delete Embed Endpoint Generate GenerationFields "
        "Image JSON Model Models Native Reply SystemOne Web"
    ).split()
}
LEGACY_HIDDEN_MODULES = {
    "Ollama.Internal.CheckedJSON",
    "Ollama.Internal.ExactJSON",
    "Ollama.Internal.JSONEndpoint",
}
PUBLIC_MODULES = LEGACY_PUBLIC_MODULES | {
    "Ollama.Native.Contracts", "Ollama.Native.Framing", "Ollama.Native.Operations",
}
HIDDEN_MODULES = LEGACY_HIDDEN_MODULES | {
    "Ollama.Internal.NativeDecision", "Ollama.Internal.NativeInference", "Ollama.Internal.NativeModels",
}
LIBRARY_DEPENDENCIES = {
    "aeson", "base", "base64-bytestring", "bytestring",
    "network-uri", "scientific", "text", "time",
}


def module_files(modules):
    return {f"src/{name.replace('.', '/')}.hs" for name in modules}


LIBRARY_FILES = module_files(PUBLIC_MODULES | HIDDEN_MODULES)
TEST_FILES = {"test/Spec.hs", "test/NativeSpec.hs", "test/DiscoveryChecks.hs"}
USER_DOCS = {
    "README.md", "CHANGELOG.md", "docs/native-coverage.md",
    "docs/prepared-operations.md",
}
PACKAGE_FILES = LIBRARY_FILES | TEST_FILES | USER_DOCS | {
    "LICENSE", "package.yaml", CABAL, "examples/Offline.hs",
}
# Preserve the legacy modules and regression suite from the initial public version.
LEGACY_FILES = module_files(LEGACY_PUBLIC_MODULES | LEGACY_HIDDEN_MODULES) | {"test/Spec.hs"}


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def inventory(root):
    manifest = root / "ci/legacy-0.1.2.0.sha256"
    files = {}
    for line in manifest.read_text().splitlines():
        digest, name = line.split("  ", 1)
        require(name not in files, f"Duplicate compatibility baseline entry: {name}")
        files[name] = digest
    return files


def check_imports(*paths):
    ghc = shutil.which("ghc")
    require(ghc is not None, "GHC is required for the library import policy")
    libdir = subprocess.check_output([ghc, "--print-libdir"], text=True).strip()
    checker = Path(__file__).with_name("check-imports.hs").resolve()
    result = subprocess.run(
        ["runghc", "-f", ghc, "-package=ghc", "-Wall", "-Wcompat", "-Werror",
         str(checker), libdir, *map(str, paths)],
        check=False,
    )
    require(result.returncode == 0, "Library import policy failed")


def check_source(root):
    reviewed = inventory(root)
    require(set(reviewed) == LEGACY_FILES, "Unexpected compatibility baseline inventory")
    require({p.name for p in root.glob("*.cabal")} == {CABAL}, "Expected one Cabal package")
    for directory in ("src", "test", "examples"):
        actual = set()
        for path in [root / directory, *(root / directory).rglob("*")]:
            require(not path.is_symlink(), f"Symlink in package sources: {path}")
            if not path.is_dir():
                actual.add(path.relative_to(root).as_posix())
        require(actual == {p for p in PACKAGE_FILES if p.startswith(f"{directory}/")},
                f"Unexpected source file inventory in {directory}: {sorted(actual)}")
    for name in PACKAGE_FILES | {"stack.yaml", "stack.yaml.lock"}:
        path = root / name
        require(path.is_file() and not path.is_symlink(), f"Expected regular file: {name}")
    for name in sorted(LEGACY_FILES):
        require(hashlib.sha256((root / name).read_bytes()).hexdigest() == reviewed[name],
                f"Legacy compatibility baseline mismatch: {name}")
    print(f"Verified {len(LEGACY_FILES)} legacy files against the public compatibility baseline", flush=True)
    check_imports(*(root / name for name in sorted(LIBRARY_FILES)))
    print(f"Verified current source inventory and {len(LIBRARY_FILES)} library import policies")


def check_archive(root, archive):
    expected = PACKAGE_FILES
    directories = {f"{PACKAGE}/{parent}" for name in expected for parent in Path(name).parents
                   if parent != Path(".")}
    directories.add(PACKAGE)
    seen = set()
    files = set()
    with tarfile.open(archive, "r:gz") as tar:
        for member in tar:
            path = member.name
            require(path not in seen, f"Duplicate archive member: {path}")
            seen.add(path)
            if member.isdir():
                require(path in directories, f"Unexpected archive directory: {path}")
                continue
            prefix, _, name = path.partition("/")
            require(member.type in (tarfile.REGTYPE, tarfile.AREGTYPE)
                    and prefix == PACKAGE and name in expected,
                    f"Unexpected archive member or type: {path}")
            with tar.extractfile(member) as contents:
                require(contents.read() == (root / name).read_bytes(),
                        f"Archive contents differ from verified source: {name}")
            files.add(name)
    require(files == expected, f"Missing archive files: {sorted(expected - files)}")
    print(f"Verified {len(files)} regular sdist files")


def check_doc_links(root):
    for name in sorted(USER_DOCS):
        source = root / name
        for target in re.findall(r"\]\(([^\s()]+)\)", source.read_text(encoding="utf-8")):
            link = urlsplit(target)
            if link.scheme or link.netloc:
                continue
            path = (source.parent / unquote(link.path)).resolve() if link.path else source
            require(path.is_file() and path.is_relative_to(root),
                    f"Broken archive link in {name}: {target}")
            if path.suffix == ".md" and link.fragment:
                headings = re.findall(r"^#{1,6} (.+)$", path.read_text(encoding="utf-8"), re.M)
                anchors = {re.sub(r"[^\w -]", "", heading.lower()).replace(" ", "-")
                           for heading in headings}
                require(unquote(link.fragment) in anchors,
                        f"Broken archive heading link in {name}: {target}")
    print("Verified relative links in shipped Markdown")


def check_registration(dump, install_root):
    packages = {}
    for paragraph in dump.read_text(encoding="utf-8").split("\n---\n"):
        fields = {}
        for line in paragraph.splitlines():
            if line[:1].isspace():
                fields[key] = (fields[key] + " " + line.strip()).strip()
            elif line:
                key, value = line.split(":", 1)
                fields[key] = value.strip()
        if fields:
            packages[fields["id"]] = fields
    candidates = [fields for fields in packages.values() if fields["name"] == "ollama-api"]
    require(len(candidates) == 1, "Expected one registered ollama-api package")
    library = candidates[0]
    require(library["version"] == VERSION, "Unexpected installed version")
    import_dirs = shlex.split(library["import-dirs"])
    require(import_dirs and all(Path(path).resolve().is_relative_to(install_root.resolve())
                                for path in import_dirs),
            "Library was not installed by the external Stack project")
    require(set(library["exposed-modules"].split()) == PUBLIC_MODULES,
            "Unexpected exposed module inventory")
    require(set(library["hidden-modules"].split()) == HIDDEN_MODULES,
            "Unexpected hidden module inventory")
    direct = library["depends"].split()
    require(set(direct) <= packages.keys(), "Unregistered direct library dependency")
    require({packages[unit]["name"] for unit in direct} == LIBRARY_DEPENDENCIES,
            "Unexpected direct library dependencies")
    checked = set()
    pending = direct[:]
    while pending:
        unit = pending.pop()
        if unit in checked:
            continue
        checked.add(unit)
        require(unit in packages, f"Unregistered runtime dependency: {unit}")
        fields = packages[unit]
        name = fields["name"].lower()
        require(name == "network-uri" or not re.search(
            r"^aws|amazonka|^http|^tls|^network|credential|^process$|^directory$",
            name,
        ), f"Unexpected runtime dependency: {name}")
        pending.extend(fields.get("depends", "").split())
    print(f"Verified {len(PUBLIC_MODULES)} exposed modules, {len(HIDDEN_MODULES)} hidden modules "
          f"and {len(checked)} runtime dependencies")


if __name__ == "__main__":
    command, *arguments = sys.argv[1:]
    {
        "source": check_source, "imports": check_imports,
        "archive": check_archive, "doc-links": check_doc_links, "registration": check_registration,
    }[command](*(Path(argument) for argument in arguments))

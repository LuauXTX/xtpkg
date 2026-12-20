"""End-to-end local registry tests. Set LUAUXTX_BIN to a qualified-import host
and XTPKG_TEST_IMPORTS=1 to additionally run source and bundled import checks.
"""
import hashlib
import json
import os
from pathlib import Path
import tempfile
from support import Harness, ROOT


def canonical(value):
    return json.dumps(value, sort_keys=True, separators=(",", ":"))


with tempfile.TemporaryDirectory(prefix="xtpkg-multi-") as temp:
    h = Harness(temp)
    h.env.pop("XTPKG_REGISTRY", None)
    cli, check = h.cli, h.check
    app = h.cwd
    first, second = h.base / "first", h.base / "other registry"
    for folder in (first, second):
        folder.mkdir()

    def release(tag, name, code, deps=None, mappings=None, version="1.0.0"):
        repo = h.base / tag
        repo.mkdir()
        dep = deps or {}
        lines = ['[package]', f'name = "{name}"', f'version = "{version}"', 'entry = "init.luau"',
                 'description = "Example"', 'license = "MIT"', 'repository = "https://example.test/repo"']
        for section, values in (("dependencies", dep), ("registries", mappings or {})):
            lines.append(f"[{section}]")
            lines.extend(f'{json.dumps(k)} = {json.dumps(v)}' for k, v in values.items())
        files = {"xtpkg.toml": "\n".join(lines) + "\n", "init.luau": code + "\n", "LICENSE": "MIT\n"}
        for filename, contents in files.items():
            (repo / filename).write_bytes(contents.encode())

        def git(*args):
            return h.run(["git", "-c", "core.hooksPath=", "-c", "core.autocrlf=false", *args], cwd=repo).strip()

        git("init", "-q")
        git("add", ".")
        git("-c", "user.name=Fixture", "-c", "user.email=test@example.invalid", "commit", "-qm", tag)
        record = {"dependencies": dep, "entry": "init.luau", "integrity": hashlib.sha256(canonical(files).encode()).hexdigest(),
                  "source": {"type": "git", "revision": git("rev-parse", "HEAD"), "url": str(repo)}}
        if mappings:
            record["registries"] = mappings
        return record

    def save(directory, packages):
        index = {}
        for name, versions in packages.items():
            data = {"name": name, "description": name, "repository": "https://example.test/repo", "versions": versions}
            filename = f"packages/{name}.json"
            (directory / filename).parent.mkdir(parents=True, exist_ok=True)
            (directory / filename).write_text(canonical(data), encoding="utf-8")
            index[name] = {"path": filename}
        (directory / "index.json").write_text(canonical({"registry_version": 1, "packages": index}), encoding="utf-8")

    a = release("a", "core", 'return "one"')
    b = release("b", "core", 'return "two"')
    parent = release("parent", "scope/widget", 'return require("core") .. ":" .. require("other:core")',
                     {"core": "^1.0.0", "other:core": "*"}, {"other": first.as_posix()})
    same = release("same", "same", "return true")
    data = {"core": {"1.0.0": b}, "scope/widget": {"1.0.0": parent}, "same": {"1.0.0": same}}
    save(first, {"core": {"1.0.0": a}, "same": {"1.0.0": same}})
    save(second, data)
    flags = ["--allow-local-sources"]
    check("official (default)" in cli("registry", "list"))
    for alias in ("git", "path", "file", "https", "BAD", "a:b", "a/b", "official", "con"):
        cli("registry", "add", alias, first, ok=False)
    for value in ("./relative", "http://host/path", "https://secret@host/path", "https://bad?token=secret", "https://host/../bad"):
        cli("registry", "add", "unsafe", value, ok=False)
    cli("registry", "add", "web", "https://EXAMPLE.test:443/registry/")
    check("https://example.test/registry" in cli("registry", "info", "web"))
    cli("registry", "remove", "web")
    cli("registry", "add", "one", first)
    cli("registry", "add", "other", second)
    cli("registry", "add", "other", first, ok=False)
    cli("registry", "default", "one")
    cli("registry", "remove", "one", ok=False)
    check(first.as_posix() in cli("config", "get", "registry"))
    check(second.as_posix() in cli("config", "get", "registry", env=dict(h.env, XTPKG_REGISTRY=str(second))))
    check("Unknown registry" in cli("info", "missing:core", ok=False))
    check("not found" in cli("info", "one:scope/widget", *flags, ok=False))
    check("other:core" in cli("search", "other:core"))
    check("other:scope/widget" in cli("search", "--registry", "other", "widget"))
    cli("search", "one:core")
    check(second.as_posix() in cli("info", "other:core", *flags))
    # Make the official index available offline without contacting a public host.
    seed = h.base / "seed.luau"
    seed.write_text('local C=require(' + json.dumps((ROOT / "src/package/Cache").as_posix()) + ')\n'
                    'C.write("metadata", require(' + json.dumps((ROOT / "src/package/Config").as_posix()) +
                    ').defaultRegistry .. "/index.json", {registry_version=1,packages={}})\n')
    h.run([h.runtime, seed])
    all_names = cli("search", "--offline", "--all")
    check("one:core" in all_names and "other:core" in all_names)

    manifest, lock = app / "xtpkg.toml", app / "xtpkg.lock"
    manifest.write_bytes(b'[package]\r\nname="demo"\r\nversion="1.0.0"\r\nentry="main.luau"\r\n'
                         b'[dependencies] # retained\r\ncore = "*" # inline\r\n'
                         b'[scripts]\r\nstart="echo test"\r\n[extra]\r\nitems = [1, 2]\r\n')
    (app / "main.luau").write_text('assert(require("core")=="one")\nassert(require("other:core")=="two")\n'
                                   'assert(require("other:scope/widget")=="two:one")\nprint("QUALIFIED_OK")\n')
    # Reproduce an unmodified format-2 lock and a cache predating registry keys.
    legacy = h.base / "legacy"
    legacy.mkdir()
    (legacy / "xtpkg.toml").write_bytes(manifest.read_bytes())
    cli("install", *flags, cwd=legacy)
    legacy_lock = legacy / "xtpkg.lock"
    before = legacy_lock.read_bytes()
    check(before.startswith(b"lock_version = 2"))
    artifact = next((h.base / "cache/packages").glob("*.json"))
    envelope = json.loads(artifact.read_text())
    old_key = json.loads(envelope["key"])
    del old_key["registry"]
    envelope["key"] = canonical(old_key)
    old_path = artifact.with_name(hashlib.sha256(envelope["key"].encode()).hexdigest() + ".json")
    old_path.write_text(canonical(envelope))
    artifact.unlink()
    cli("install", "--frozen", *flags, cwd=legacy)
    check(legacy_lock.read_bytes() == before and not artifact.exists())
    cli("add", "other:core", *flags, cwd=legacy)
    check(legacy_lock.read_bytes().startswith(b"lock_version = 3") and artifact.exists())
    cli("install", "--frozen", *flags, cwd=legacy)
    cli("add", "same", *flags)
    cli("add", "other:scope/widget@^1.0.0", *flags)
    check(b'core = "*" # inline\r\n' in manifest.read_bytes())
    check(b'[scripts]\r\nstart="echo test"\r\n[extra]\r\nitems = [1, 2]' in manifest.read_bytes())
    check(second.as_posix() in manifest.read_text() and first.as_posix() in manifest.read_text())
    cli("add", "other:core", *flags)
    cli("add", "other:same", *flags)
    check("other:core" in cli("list", "other:scope/widget", "--tree"))
    check("up to date" in cli("outdated", "other:core", *flags))
    check(lock.read_text().startswith("lock_version = 3"))
    old = lock.read_bytes()
    # Forged references to the identically named first registry must fail
    # even when both releases have the same version or the same Git commit.
    lines = old.decode().splitlines()
    ref_line = next(i for i, line in enumerate(lines) if line.startswith("references = "))
    refs = json.loads(json.loads(lines[ref_line].split(" = ", 1)[1]))
    refs["other:same"] = refs["same"]
    lines[ref_line] = "references = " + json.dumps(canonical(refs))
    lock.write_text("\n".join(lines) + "\n")
    check("relationship" in cli("install", "--frozen", *flags, ok=False))
    lock.write_bytes(old)
    imports = json.loads((app / "packages/.xtpkg-imports.json").read_text())
    check(imports["core"]["path"] != imports["other:core"]["path"])
    check(all(":" not in row["path"] for row in imports.values()))
    keys = [json.loads(json.loads(f.read_text())["key"]) for f in (h.base / "cache/packages").glob("*.json")]
    check({k["registry"] for k in keys if k["name"] == "same"} == {first.as_posix(), second.as_posix()})
    if os.environ.get("XTPKG_TEST_IMPORTS"):
        check("QUALIFIED_OK" in h.run([h.runtime, "main.luau"]))
        exe = app / ("demo.exe" if os.name == "nt" else "demo")
        h.run([h.runtime, "build", "main.luau", "--standalone", "-o", exe])
        check("QUALIFIED_OK" in h.run([exe]))
    else:
        adapter = 'local adapter = require("./packages/.xtpkg-imports")\nassert(adapter.require("other:core") == "two")'
        (app / "adapter.luau").write_text(adapter)
        h.run([h.runtime, "adapter.luau"])

    # Rebind the global name. The committed project mapping takes precedence.
    cli("registry", "remove", "other")
    cli("registry", "add", "other", first)
    cli("install", "--locked", *flags)
    portable = dict(h.env, XTPKG_CONFIG_HOME=str(h.base / "fresh-config"))
    cli("install", "--frozen", *flags, env=portable)
    check(lock.read_bytes() == old)
    original = manifest.read_bytes()
    manifest.write_bytes(original.replace(second.as_posix().encode(), first.as_posix().encode()))
    for command in (["install"], ["install", "--frozen"], ["update", "other:core"]):
        check("differs from the lock" in cli(*command, *flags, ok=False))
    check(lock.read_bytes() == old)
    manifest.write_bytes(original)
    lock.unlink()
    cli("install", "--offline", *flags, env=portable)
    check(lock.read_bytes() == old)
    data["core"]["1.1.0"] = release("new", "core", 'return "two-new"', version="1.1.0")
    save(second, data)
    check("1.1.0" in cli("outdated", "other:core", *flags))
    cli("update", "other:core", *flags)
    check('version = "1.1.0"' in lock.read_text())
    cli("remove", "other:core", *flags)
    check("other:core" not in json.loads((app / "packages/.xtpkg-imports.json").read_text()))
    check((app / "packages/core/init.luau").exists())
    check("Verified" in cli("cache", "verify"))
    cli("publish", "--registry", "unknown", cwd=h.base / "parent", ok=False)
    cli("publish", "one:wrong", "--dry-run", cwd=h.base / "parent", ok=False)
    check(first.as_posix() in cli("publish", "one:scope/widget", "--dry-run", cwd=h.base / "parent"))
    output = cli("publish", "--registry", "one", cwd=h.base / "parent")
    check(first.as_posix() in output)
    submission = json.loads((h.base / "parent/xtpkg-submission.json").read_text())
    version = submission["versions"]["1.0.0"]
    check(version["dependencies"]["other:core"] == "*" and version["registries"]["other"] == first.as_posix())
    print(f"PASS: {h.count} multi-registry integration assertions")

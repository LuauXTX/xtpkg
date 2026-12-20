local R = require("../src/package/Resolver")
local M = require("../src/package/Manifest")
local L = require("../src/package/Lockfile")
local J = require("../src/package/Json")
local V = require("../src/registry/Metadata")
local count = 0
local function check(x) count += 1; assert(x, "resolver check " .. count) end
local function fails(fn, match)
    local ok, err = pcall(fn); check(not ok and tostring(err):find(match, 1, true) ~= nil)
end
local revision = string.rep("a", 40)
local function record(deps)
    return { source = { type = "git", url = "https://example.com/repo", revision = revision }, dependencies = deps or {}, entry = "init.luau", integrity = string.rep("b", 64) }
end
local data = {
    ["ex/a"] = { name = "ex/a", description = "A", repository = "https://example.com/a", versions = { ["1.0.0"] = record({ ["ex/shared"] = "^1.0.0" }), ["2.0.0"] = record({ ["ex/shared"] = "^2.0.0" }) } },
    ["ex/b"] = { name = "ex/b", description = "B", repository = "https://example.com/b", versions = { ["1.0.0"] = record({ ["ex/shared"] = "^1.0.0" }) } },
    ["ex/shared"] = { name = "ex/shared", description = "S", repository = "https://example.com/s", versions = { ["1.0.0"] = record(), ["1.9.0"] = record(), ["2.0.0"] = record(), ["3.0.0-beta"] = record() } },
}
local reads = 0
local client = { base = "fixture", package = function(_, name) reads += 1; if not data[name] then error("Missing package " .. name, 0) end; return V.validate(data[name], name) end }
local function manifest(deps) return M.validate({ package = { name = "app", version = "1.0.0", entry = "src/main.luau" }, dependencies = deps }) end
local function resolve(deps, options) options = options or {}; options.client = client; return R.resolve(process.cwd(), manifest(deps), options) end
local lock = resolve({ ["ex/a"] = "*", ["ex/b"] = "*" })
check(lock.packages["ex/a"].version == "1.0.0") -- backtrack from 2.0
check(lock.packages["ex/shared"].version == "1.9.0")
check(lock.packages["ex/a"].dependencies["ex/shared"] == "1.9.0")
local rendered = L.render(lock)
check(rendered == L.render(resolve({ ["ex/b"] = "*", ["ex/a"] = "*" })))
fails(function() resolve({ ["ex/a"] = "^2.0.0", ["ex/b"] = "*" }) end, "app -> ex/b@* -> ex/shared@^1.0.0")
fails(function() resolve({ missing = "*" }) end, "Missing package missing")
fails(function() resolve({ ["ex/a"] = "^9.0.0" }) end, "no version/source satisfies")
data["ex/shared"].versions["1.9.0"].dependencies = { ["ex/b"] = "*" }
data["ex/shared"].versions["1.0.0"].dependencies = { ["ex/b"] = "*" }
fails(function() resolve({ ["ex/b"] = "*" }) end, "Circular dependency")
data["ex/shared"].versions["1.9.0"].dependencies = {}; data["ex/shared"].versions["1.0.0"].dependencies = {}
local prev = resolve({ ["ex/shared"] = "1.0.0" })
check(resolve({ ["ex/shared"] = "*" }, { previous = prev }).packages["ex/shared"].version == "1.0.0")
check(resolve({ ["ex/shared"] = "*" }, { previous = prev, update = true }).packages["ex/shared"].version == "2.0.0")
check(resolve({ ["ex/shared"] = ">=3.0.0-beta" }).packages["ex/shared"].version == "3.0.0-beta")
fails(function() M.decode('[package]\nname = "../bad"\nversion="1.0.0"\nentry="main.luau"') end, "Invalid package.name")
fails(function() M.decode('[package]\nname="a"\nversion="01.0.0"\nentry="main.luau"') end, "Invalid semantic version")
fails(function() M.decode('[package]\nname="a"\nversion="1.0.0"\nentry="../main.luau"') end, "safe relative")
fails(function() V.index({ registry_version = 1, packages = { bad = { path = "../a.json" } } }) end, "Unsafe")
fails(function() V.index(J.decode('{"registry_version":1,"packages":[]}')) end, "Invalid registry index")
fails(function() V.dependencies(J.null) end, "must be an object")
fails(function() V.dependencies(J.decode('[]')) end, "must be an object")
local invalid = J.decode(J.encode(data["ex/a"])); invalid.versions["1.0.0"].source.revision = "main"
fails(function() V.validate(invalid, "ex/a") end, "immutable")
invalid = J.decode(J.encode(data["ex/a"])); invalid.versions["1.0.0"].dependencies = { bad = "path:../x" }
fails(function() V.validate(invalid, "ex/a") end, "Registry dependencies")
local corrupt = J.decode(J.encode(lock)); corrupt.packages["ex/shared"].version = "1.0.0"
fails(function() L.validate(corrupt) end, "relationship")
check(L.matches(lock, manifest(lock.roots), process.cwd()))
local pruned = L.prune(lock, manifest({ ["ex/b"] = "*" }), process.cwd())
check(pruned.packages["ex/a"] == nil and pruned.packages["ex/shared"].version == "1.9.0")
check(L.prune(lock, manifest({ ["ex/b"] = "^1.0.0" }), process.cwd()) == nil)
local I = require("../src/registry/Identity")
local left, right = "https://left.example.test", "https://right.example.test"
check(I.location("https://LEFT.example.test:443/") == left)
check(I.key("ex/a", left, right) ~= I.key("ex/a", right, right))
fails(function() I.mappings({ git = left }, false) end, "reserved")
fails(function() I.mappings({ official = left }, false) end, "redirected")
fails(function() I.mappings(J.decode("[]"), false) end, "object")
fails(function() I.mappings({ other = process.cwd() }, false) end, "local registry")
fails(function() V.dependencies({ ["other:pkg"] = "*" }) end, "Unknown registry alias")
fails(function() V.dependencies({ ["other:pkg"] = "path:../pkg" }, {other=left}) end, "version ranges")
fails(function() V.index({ registry_version=1, packages={ bad={path="index.json"} } }) end, "registry index")
local Cache = require("../src/package/Cache")
local function seed(base, name, versions)
    local file = "packages/" .. name .. ".json"
    Cache.write("metadata", base .. "/index.json", {registry_version=1,packages={[name]={path=file}}})
    Cache.write("metadata", base .. "/" .. file, {name=name,description="test",repository=base .. "/repo",versions=versions})
end
local a1 = record({["remote:lib"]="*"})
a1.registries = { remote = right }
local b1 = record({["remote:lib"]="*"})
b1.registries = { remote = left }
seed(left, "lib", {["1.0.0"]=a1})
seed(right, "lib", {["1.0.0"]=b1})
local function multi(deps, default)
    local m = manifest(deps)
    m.registries = {left=left, duplicate=left, right=right}
    return R.resolve(process.cwd(),m,{offline=true,registry=default})
end
fails(function() multi({["left:lib"]="*"}) end, "Circular dependency")
seed(right,"lib",{["1.0.0"]=record()})
local graph = multi({["left:lib"]="*", ["duplicate:lib"]="*"}, left)
check(graph.references["left:lib"] == graph.references["duplicate:lib"])
local parent = graph.packages[graph.references["left:lib"]]
check(graph.packages[parent.references["remote:lib"]].registry == right)
check(L.render(graph) == L.render(multi({["duplicate:lib"]="*", ["left:lib"]="*"}, right)))
fails(function() multi({["left:lib"]="*", ["duplicate:lib"]="^2.0.0"}) end, "no version/source satisfies")
local wrong = J.decode(J.encode(graph))
wrong.packages[graph.references["left:lib"]].references["remote:lib"] = graph.references["left:lib"]
fails(function() L.validate(wrong) end, "violates registry")
print("Resolver/manifest/metadata checks passed: " .. count)

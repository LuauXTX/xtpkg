local Config = require("../package/Config")
local Identity = require("../registry/Identity")
local Client = require("../registry/Client")
local Manifest = require("../package/Manifest")
local Lockfile = require("../package/Lockfile")
local Util = require("../package/Util")
local SemVer = require("../package/SemVer")
return { run = function(args)
    if args._[3] then error("Usage: xtpkg outdated [package]", 0) end
    local manifest, lock = Manifest.load(process.cwd()), Lockfile.load(process.cwd())
    if args._[2] and not manifest.dependencies[args._[2]] then error("Not a direct dependency: " .. args._[2], 0) end
    local context, pool, count = Config.context(manifest), Client.pool(args), 0
    if lock and not lock.legacy then Lockfile.checkBindings(lock, manifest, context) end
    for _, name in ipairs(Util.keys(manifest.dependencies)) do
        if args._[2] and args._[2] ~= name then continue end
        local spec = manifest.dependencies[name]
        if Util.pathSpec(spec) or spec:sub(1, 4) == "git+" then continue end
        local bare, base = Identity.resolve(name, context.aliases, context.default)
        local client = pool(base)
        local versions = SemVer.sort(Util.keys(client:package(bare).versions)); local compatible, latest
        for _, v in ipairs(versions) do
            if not latest and not SemVer.parse(v).pre then latest = v end
            if not compatible and SemVer.satisfies(v, spec) then compatible = v end
        end
        local p = lock and lock.packages[Lockfile.target(lock, name)]
        local current = p and p.version
        if not current or (compatible and SemVer.compare(compatible, current) > 0) or (latest and SemVer.compare(latest, current) > 0) then
            if count == 0 then print("PACKAGE  CURRENT  COMPATIBLE  LATEST-STABLE") end
            print(name .. "  " .. (current or "uninstalled") .. "  " .. (compatible or "none") .. "  " .. (latest or "none")); count += 1
        end
    end
    if count == 0 then print("All registry dependencies are up to date.") end
end }

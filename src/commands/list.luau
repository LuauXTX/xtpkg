local Manifest = require("../package/Manifest")
local Lockfile = require("../package/Lockfile")
local Util = require("../package/Util")
return { run = function(args)
    if args._[3] then error("Usage: xtpkg list [package] [--tree]", 0) end
    local manifest = Manifest.load(process.cwd()); local lock = Lockfile.load(process.cwd())
    local names = Util.keys(manifest.dependencies)
    if args._[2] then
        if not manifest.dependencies[args._[2]] then error("Not a direct dependency: " .. args._[2], 0) end
        names = {args._[2]}
    end
    if #names == 0 then print("No dependencies."); return end
    local shown = {}
    local function display(name, prefix, spec, owner)
        local id = lock and Lockfile.target(owner, name)
        local p = id and lock.packages[id]
        local origin = if p and p.registry and lock.references then "  [" .. p.registry .. "]" else ""
        print(prefix .. name .. (spec and " " .. spec or "") .. (p and " -> " .. p.version or " (not installed)") .. origin)
        if args.tree and p and p.dependencies then
            if shown[id] then print(prefix .. "  (shared; shown above)"); return end
            shown[id] = true
            for _, child in ipairs(Util.keys(p.dependencies)) do display(child, prefix .. "  ", p.requirements[child], p) end
        end
    end
    for _, name in ipairs(names) do display(name, "", manifest.dependencies[name], lock) end
end }

local Identity = require("../registry/Identity")
local Client = require("../registry/Client")
local Util = require("../package/Util")
local SemVer = require("../package/SemVer")
return { run = function(args)
    if not args._[2] or args._[3] then error("Usage: xtpkg info <package>", 0) end
    local name, alias = Identity.split(args._[2])
    local base = Client.select(Client.context(), alias)
    local p = Client.pool(args)(base):package(name)
    print("Registry: " .. base)
    print(p.name .. "\n" .. p.description .. "\nRepository: " .. p.repository)
    for _, version in ipairs(SemVer.sort(Util.keys(p.versions))) do print("  " .. version .. "  " .. p.versions[version].source.revision) end
end }

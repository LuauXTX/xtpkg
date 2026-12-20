local Client = require("../registry/Client")
local Util = require("../package/Util")
return { run = function(args)
    local term = args._[2] or ""
    local alias, query = term:match("^([^:]+):(.*)$")
    if args._[3] or (args.all and (alias or args.registry)) or (alias and args.registry) then
        error("Usage: xtpkg search [alias:term|term] [--registry alias|--all]", 0)
    end
    local context, pool, count = Client.context(), Client.pool(args), 0
    term = (query or term):lower()
    local seen, available = {}, 0
    local function search(key)
        local base = Client.select(context, key)
        if seen[base] then return end
        seen[base] = true
        local ok, index = pcall(function() return pool(base):index() end)
        if not ok then
            if args.all and args.offline and tostring(index):find("Offline registry metadata is missing", 1, true) then
                args.log("Skipping uncached registry in offline search: " .. base)
                return
            end
            error(index, 0)
        end
        available += 1
        for _, name in ipairs(Util.keys(index.packages)) do
            local description = index.packages[name].description or ""
            if name:find(term, 1, true) or description:lower():find(term, 1, true) then
                print((key and key .. ":" or "") .. name .. "  " .. description)
                count += 1
            end
        end
    end
    if args.all then
        for _, key in ipairs(Util.keys(context.aliases)) do search(key) end
        search(nil)
    else search(alias or args.registry) end
    if available == 0 then error("No cached registry indexes available", 0) end
    if count == 0 then print("No matching packages.") end
end }

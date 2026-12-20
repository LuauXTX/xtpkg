local Config = require("../package/Config")
local Identity = require("../registry/Identity")
local Util = require("../package/Util")

return { run = function(args)
    local action, alias, value = args._[2], args._[3], args._[4]
    if args._[5] then error("Too many registry arguments", 0) end
    if (action == "list" and not alias) or (action == "info" and alias and not value) then
        local context = Config.context()
        if alias then
            Identity.alias(alias)
            if not context.aliases[alias] then error("Unknown registry alias: " .. alias, 0) end
        end
        local shown = false
        for _, name in ipairs(alias and {alias} or Util.keys(context.aliases)) do
            local base = context.aliases[name]
            local current = base == context.default and (not context.selected or name == context.selected or process.getenv("XTPKG_REGISTRY"))
            print(name .. (current and " (default)" or "") .. "  " .. base)
            shown = shown or current
        end
        if not alias and not shown then print("(default)  " .. context.default) end
    elseif alias and ((action == "add" and value) or ((action == "remove" or action == "default") and not value)) then
        Config.manage(action, alias, value)
        args.log("Saved registry configuration for " .. alias)
    else error("Usage: xtpkg registry add <alias> <url> | remove <alias> | list | info <alias> | default <alias>", 0) end
end }

local fs = require("system/fs")
local path = require("system/path")
local Json = require("./Json")
local Util = require("./Util")
local Config = {}
local Identity = require("../registry/Identity")
Config.defaultRegistry = Identity.official
function Config.data()
    if process.getenv("COMSPEC") then return path.join(assert(process.getenv("LOCALAPPDATA"), "LOCALAPPDATA is required"), "xtpkg") end
    return path.join(process.getenv("XDG_DATA_HOME") or path.join(assert(process.getenv("HOME"), "HOME is required"), ".local", "share"), "xtpkg")
end
function Config.global()
    return Util.absolute(process.cwd(), process.getenv("XTPKG_GLOBAL_DIR") or path.join(Config.data(), "global"))
end
function Config.home()
    local base = process.getenv("XTPKG_CONFIG_HOME") or process.getenv("APPDATA") or process.getenv("XDG_CONFIG_HOME")
    return base and path.join(base, "xtpkg") or path.join(assert(process.getenv("HOME"), "Set XTPKG_CONFIG_HOME"), ".config", "xtpkg")
end
function Config.cache()
    local explicit = process.getenv("XTPKG_CACHE_DIR")
    if explicit then return Util.absolute(process.cwd(), explicit) end
    local windows, xdg = process.getenv("LOCALAPPDATA"), process.getenv("XDG_CACHE_HOME")
    if windows then return path.join(windows, "xtpkg", "cache") end
    if xdg then return path.join(xdg, "xtpkg") end
    return path.join(assert(process.getenv("HOME"), "Set XTPKG_CACHE_DIR"), ".cache", "xtpkg")
end
function Config.load()
    local filename = path.join(Config.home(), "config.json"); Util.noLinks(filename)
    if not fs.exists(filename) then return {} end
    if fs.stat(filename):await().size > 65536 then error("Configuration exceeds size limit", 0) end
    local t = Json.decode(fs.readSync(filename), 65536)
    if not Json.object(t) then error("Invalid configuration", 0) end
    return t
end
function Config.validateRegistry(value) return Identity.location(value, true) end
function Config.context(manifest)
    local t = Config.load()
    if t.registries ~= nil and not Json.object(t.registries) then error("Invalid configured registry mappings", 0) end
    local aliases = Identity.mappings(t.registries or {}, true)
    aliases.official = Config.defaultRegistry
    local selected = t.defaultRegistry
    if selected and not aliases[selected] then error("Unknown configured default registry", 0) end
    local default = aliases[selected] or Config.validateRegistry(t.registry or Config.defaultRegistry)
    local env = process.getenv("XTPKG_REGISTRY")
    if env then default = Config.validateRegistry(env) end
    for alias, url in pairs(manifest and manifest.registries or {}) do
        if alias == "default" then default = url else aliases[alias] = url end
    end
    return { aliases = aliases, default = default, selected = selected }
end
function Config.registry() return Config.context().default end

local function save(t)
    local data = Json.pretty(t)
    if #data > 65536 then error("Configuration exceeds size limit", 0) end
    Util.noLinks(Config.home()); Util.mkdir(Config.home())
    local filename = path.join(Config.home(), "config.json"); local temp = filename .. "." .. Util.id()
    fs.writeSync(temp, data); fs.rename(temp, filename):await()
end
function Config.set(key, value)
    if key ~= "registry" then error("Unknown config key: " .. tostring(key), 0) end
    local t = Config.load()
    t.registry, t.defaultRegistry = Config.validateRegistry(value), nil
    save(t)
end
function Config.manage(action, alias, value)
    Identity.alias(alias)
    local t = Config.load()
    local mappings = Identity.mappings(t.registries or {}, true)
    if action == "add" then
        if mappings[alias] or alias == "official" then error("Registry alias already exists: " .. alias, 0) end
        local base = Identity.location(value)
        if not base:match("^https://") then
            Util.noLinks(base)
            if not fs.exists(base) or not fs.stat(base):await().isDirectory then error("Local registry directory does not exist", 0) end
        end
        mappings[alias] = base
    elseif action == "remove" then
        if alias == "official" then error("Cannot remove the official registry", 0) end
        if not mappings[alias] then error("Unknown registry alias: " .. alias, 0) end
        if t.defaultRegistry == alias then error("Select a different default registry before removing " .. alias, 0) end
        mappings[alias] = nil
    elseif action == "default" then
        local url = if alias == "official" then Identity.official else mappings[alias]
        if not url then error("Unknown registry alias: " .. alias, 0) end
        t.defaultRegistry, t.registry = alias, url
    else error("Unknown registry action", 0) end
    t.registries = Identity.mappings(mappings, true)
    save(t)
end
return Config

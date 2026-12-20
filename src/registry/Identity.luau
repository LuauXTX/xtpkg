-- Registry aliases have lexical scope. Only canonical locations identify sources.
local path = require("system/path")
local Util = require("../package/Util")
local Json = require("../package/Json")
local Identity = {}
Identity.official = "https://raw.githubusercontent.com/LuauXTX/xtpkg-registry/main"
local reserved = { git = true, path = true, http = true, https = true, file = true, default = true }

function Identity.alias(value)
    if not Util.name(value) or value:find("/", 1, true) or reserved[value] then
        error("Invalid or reserved registry alias: " .. tostring(value), 0)
    end
    return value
end

function Identity.split(request)
    if type(request) ~= "string" then error("Invalid dependency name", 0) end
    local alias, name = request:match("^([^:]+):(.+)$")
    if alias then Identity.alias(alias) else name = request end
    if not Util.name(name) then error("Invalid dependency name: " .. request, 0) end
    return name, alias
end

function Identity.location(value, legacy)
    if type(value) ~= "string" or value == "" or #value > 2048 or value:find("%c") then error("Invalid registry location", 0) end
    if value:lower():sub(1, 8) == "https://" then
        local authority, rest = value:sub(9):match("^([^/]+)(.*)$")
        local host, port
        if authority then host, port = authority:match("^([%w.-]+):(%d+)$") end
        host = host or authority
        if not host or #host > 253 or host:find("%.%.") or host:match("^%.") or host:match("%.$")
            or not rest:match("^[%w%._~/-]*$") or (port and (tonumber(port) < 1 or tonumber(port) > 65535)) then
            error("Registry must be credential-free HTTPS without query or fragment", 0)
        end
        for label in host:gmatch("[^.]+") do
            if #label > 63 or not label:match("^[%w-]+$") or label:match("^%-") or label:match("%-$") then error("Invalid registry host", 0) end
        end
        for part in rest:gmatch("[^/]+") do
            if part == "." or part == ".." then error("Unsafe registry URL path", 0) end
        end
        local suffix = if port and tonumber(port) ~= 443 then ":" .. tonumber(port) else ""
        return "https://" .. host:lower() .. suffix .. rest:gsub("/+$", "")
    end
    if value:find("://", 1, true) or value:match("^[%a][%w+.-]+:") or value:match("^%a:[^/\\]") then
        error("Registry must be credential-free HTTPS or an absolute local directory", 0)
    end
    if legacy and not path.isAbsolute(value) then value = Util.absolute(process.cwd(), value) end
    local normalized = path.normalize(value)
    if not path.isAbsolute(normalized) or normalized:sub(1,2) == "//"
        or (process.getenv("COMSPEC") and not normalized:match("^%a:/"))
        or normalized:gsub("^%a:/", ""):find(":", 1, true) then
        error("Registry must be HTTPS or an absolute local directory", 0)
    end
    return normalized
end

function Identity.mappings(raw, allowLocal, project)
    if not Json.object(raw) then error("Registries must be an object", 0) end
    local result, n = {}, 0
    for alias, location in pairs(raw) do
        n += 1
        if n > 256 then error("Too many registry mappings", 0) end
        if not project or alias ~= "default" then Identity.alias(alias) end
        local base = Identity.location(location)
        if alias == "official" and base ~= Identity.official then error("The official registry cannot be redirected", 0) end
        if not allowLocal and not base:match("^https://") then error("Remote package metadata cannot reference a local registry", 0) end
        result[alias] = base
    end
    return result
end

function Identity.resolve(request, mappings, inherited)
    local name, alias = Identity.split(request)
    if not alias then return name, inherited end
    local base = mappings and mappings[alias]
    if not base and alias == "official" then base = Identity.official end
    if not base then error("Unknown registry alias: " .. alias, 0) end
    return name, base
end

-- Keep the original flat keys for the default registry. Other keys are
-- deterministic even when two packages bind the same alias differently.
function Identity.key(name, base, default)
    if not base or base == default then return name end
    return Util.sha(base) .. ":" .. name
end

function Identity.directory(id, package)
    if id == package.name then return package.name end
    return "_r/" .. Util.sha(package.registry):sub(1, 24) .. "/" .. package.name
end

return Identity

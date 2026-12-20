local fs = require("system/fs")
local path = require("system/path")
local legacyToml = require("serde/toml")
local Json = require("./Json")
local Util = require("./Util")
local SemVer = require("./SemVer")
local Manifest = require("./Manifest")
local Identity = require("../registry/Identity")
local Lockfile = {}
function Lockfile.empty() return { lock_version = 2, roots = {}, packages = {} } end
function Lockfile.target(owner, request)
    return if owner.references then owner.references[request] else request
end

-- v2 recorded the one registry on each package. Preserve its origin even if
-- the caller has since changed their machine-wide default.
function Lockfile.default(lock)
    if lock.defaultRegistry then return lock.defaultRegistry end
    local base
    for _, p in pairs(lock.packages) do
        if p.registry then
            if base and p.registry ~= base then error("Conflicting registry identities in v2 lockfile", 0) end
            base = p.registry
        end
    end
    return base
end

local function validateSource(p)
    for _, flag in ipairs({ "external", "localSource" }) do
        if p[flag] ~= nil and type(p[flag]) ~= "boolean" then error("Invalid lockfile source flag", 0) end
    end
    if p.registry ~= nil and Identity.location(p.registry) ~= p.registry then error("Noncanonical locked registry", 0) end
    if type(p.source) ~= "string" or p.source:find("%c") then error("Unsafe lockfile source", 0) end
    if p.source:sub(1, 5) == "path:" then
        if p.registry or p.external or p.localSource or not path.isAbsolute(p.source:sub(6)) or p.revision ~= p.integrity then
            error("Invalid local snapshot identity", 0)
        end
    else
        if p.source:sub(1, 4) ~= "git+" or not Util.revision(p.revision) then error("Lockfile needs an immutable Git commit", 0) end
        if (p.registry ~= nil) == (p.external == true) then error("Invalid registry or external Git identity", 0) end
        if p.localSource then
            if not p.registry or not path.isAbsolute(p.registry) or not path.isAbsolute(p.source:sub(5)) then error("Unsafe local Git source", 0) end
        elseif not Util.url(p.source:sub(5)) then error("Unsafe lockfile source", 0) end
    end
    if not Util.checksum(p.integrity) or not Util.relative(p.entry) or not p.entry:match("%.luau?$") then error("Lockfile is missing verified integrity/entrypoint", 0) end
    SemVer.parse(p.version)
end

function Lockfile.validate(lock)
    if not Json.object(lock) or (lock.lock_version ~= 2 and lock.lock_version ~= 3) or not Json.object(lock.roots) or not Json.object(lock.packages) then
        error("Malformed or unsupported xtpkg.lock; run xtpkg install to regenerate it", 0)
    end
    local multi = lock.lock_version == 3
    if multi then
        if Identity.location(lock.defaultRegistry) ~= lock.defaultRegistry then error("Noncanonical lockfile default", 0) end
        lock.registries = Identity.mappings(lock.registries, true)
    elseif lock.defaultRegistry or lock.references or lock.registries then error("Unexpected v3 fields in v2 lockfile", 0) end
    local count = 0
    for _, p in pairs(lock.packages) do
        count += 1
        if count > 256 or not Json.object(p) or not Util.name(p.name) then error("Unsafe lockfile package identity or excessive package count", 0) end
        validateSource(p)
        if not Json.object(p.dependencies) or not Json.object(p.requirements) then error("Missing lockfile dependency relationships", 0) end
        if p.registries ~= nil then
            if not multi then error("Unexpected registry mappings in v2 lockfile", 0) end
            p.registries = Identity.mappings(p.registries, p.source:sub(1,5) == "path:" or (p.registry and path.isAbsolute(p.registry)), true)
        end
    end
    local default = Lockfile.default(lock)
    local function edges(owner, requirements)
        if multi then
            if not Json.object(owner.references) then error("Missing lockfile references", 0) end
            for request in pairs(owner.references) do if not requirements[request] then error("Unexpected lockfile reference", 0) end end
        elseif owner.references then error("Unexpected references in v2 lockfile", 0) end
        for request, spec in pairs(requirements) do
            local name, base = Identity.resolve(request, owner.registries, owner.registry or default)
            if not multi and request ~= name then error("Qualified dependency requires a v3 lockfile", 0) end
            Manifest.specification(spec, request ~= name or (owner ~= lock and owner.source:sub(1,5) ~= "path:"))
            local id = Lockfile.target(owner, request)
            local child = lock.packages[id]
            if not child or child.name ~= name then error("Broken lockfile dependency relationship: " .. request, 0) end
            if Util.pathSpec(spec) then
                if child.source:sub(1,5) ~= "path:" or (owner ~= lock and child.source ~= "path:" .. Util.localPath(owner.source:sub(6), spec)) then
                    error("Locked local dependency source does not match its declaration", 0)
                end
            elseif spec:sub(1,4) == "git+" then
                if not child.external or child.source .. "#" .. child.revision ~= spec then error("Locked Git source does not match declaration", 0) end
            elseif not base or child.registry ~= base or not SemVer.satisfies(child.version, spec) then
                error("Locked dependency relationship violates registry or version range: " .. request, 0)
            end
            if owner ~= lock and owner.dependencies[request] ~= child.version then error("Broken lockfile dependency relationship", 0) end
        end
    end
    for id, p in pairs(lock.packages) do
        if id ~= Identity.key(p.name, p.registry, default) then error("Contradictory locked registry/package identity", 0) end
        for child in pairs(p.dependencies) do if not p.requirements[child] then error("Broken lockfile dependency relationship", 0) end end
        edges(p, p.requirements)
    end
    edges(lock, lock.roots)
    local visiting, done = {}, {}
    local function visit(id, depth)
        if depth > 128 or visiting[id] then error("Circular or excessively deep lockfile dependency graph", 0) end
        if done[id] then return end
        visiting[id] = true
        local p = lock.packages[id]
        for child in pairs(p.dependencies) do visit(Lockfile.target(p, child), depth + 1) end
        visiting[id] = nil; done[id] = true
    end
    for name in pairs(lock.roots) do visit(Lockfile.target(lock, name), 0) end
    for name in pairs(lock.packages) do if not done[name] then error("Unreachable package in lockfile: " .. name, 0) end end
    return lock
end

function Lockfile.checkBindings(lock, manifest, context)
    local default = Lockfile.default(lock)
    local pinned = false
    for request in pairs(lock.roots) do
        if not request:find(":", 1, true) then pinned = true; break end
    end
    if pinned and manifest.registries.default and default and manifest.registries.default ~= default then
        error("Project default registry differs from the lock. Review and regenerate xtpkg.lock explicitly.", 0)
    end
    for request in pairs(manifest.dependencies) do
        local _, alias = Identity.split(request)
        if alias then
            local _, base = Identity.resolve(request, context.aliases)
            if lock.registries and lock.registries[alias] and base ~= lock.registries[alias] then
                error("Registry alias " .. alias .. " differs from the lock. Review and regenerate xtpkg.lock explicitly.", 0)
            end
        end
    end
    if pinned and default then
        if context.default ~= default then
            for request, spec in pairs(manifest.dependencies) do
                if not lock.roots[request] and not request:find(":", 1, true)
                    and not Util.pathSpec(spec) and spec:sub(1,4) ~= "git+" then
                    error("Default registry differs from the lock. Qualify the new package or restore the original default.", 0)
                end
            end
        end
        context.default = default
    end
end

function Lockfile.matches(lock, manifest, directory)
    if not lock or lock.legacy or Json.encode(lock.roots) ~= Json.encode(manifest.dependencies) then return false end
    for name, spec in pairs(manifest.dependencies) do
        if Util.pathSpec(spec) and lock.packages[Lockfile.target(lock, name)].source ~= "path:" .. Util.localPath(directory, spec) then return false end
    end
    return true
end
function Lockfile.prune(lock, manifest, directory)
    local result = { lock_version = lock.lock_version, roots = table.clone(manifest.dependencies), packages = {} }
    if lock.references then result.defaultRegistry, result.references, result.registries = lock.defaultRegistry, {}, {} end
    local function visit(id)
        if result.packages[id] then return end
        local p = lock.packages[id]
        result.packages[id] = table.clone(p)
        for child in pairs(p.dependencies) do visit(Lockfile.target(p, child)) end
    end
    for request, spec in pairs(manifest.dependencies) do
        if lock.roots[request] ~= spec then return nil end
        local id = Lockfile.target(lock, request)
        if Util.pathSpec(spec) and lock.packages[id].source ~= "path:" .. Util.localPath(directory, spec) then return nil end
        if result.references then
            result.references[request] = id
            local _, alias = Identity.split(request)
            if alias then result.registries[alias] = lock.registries[alias] end
        end
        visit(id)
    end
    if not next(result.packages) then return Lockfile.empty() end
    return Lockfile.validate(result)
end
local fields = { "name", "version", "source", "revision", "integrity", "entry", "registry", "external", "localSource", "requirements", "dependencies", "registries", "references" }
function Lockfile.render(lock)
    Lockfile.validate(lock)
    local lines = { "lock_version = " .. lock.lock_version, "roots = " .. Json.encode(Json.encode(lock.roots)) }
    if lock.references then
        table.insert(lines, "defaultRegistry = " .. Json.encode(lock.defaultRegistry))
        table.insert(lines, "registries = " .. Json.encode(Json.encode(lock.registries)))
        table.insert(lines, "references = " .. Json.encode(Json.encode(lock.references)))
    end
    for _, name in ipairs(Util.keys(lock.packages)) do
        table.insert(lines, "\n[packages." .. Json.encode(name) .. "]")
        local p = lock.packages[name]
        for _, field in ipairs(fields) do
            local value = p[field]
            if value ~= nil then table.insert(lines, field .. " = " .. Json.encode(type(value) == "table" and Json.encode(value) or value)) end
        end
    end
    local text = table.concat(lines, "\n") .. "\n"
    if #text > 4 * 1024 * 1024 then error("Lockfile exceeds size limit", 0) end
    return text
end
function Lockfile.load(directory)
    local filename = path.join(directory, "xtpkg.lock"); Util.noLinks(filename)
    if not fs.exists(filename) then return nil end
    if fs.stat(filename):await().size > 4 * 1024 * 1024 then error("Lockfile exceeds size limit", 0) end
    local text = fs.readSync(filename)
    if text:match("^lock_version%s*=%s*1%s") then
        local old = legacyToml.decode(text)
        if type(old.packages) ~= "table" then old.packages = {} end
        for name in pairs(old.packages) do if not Util.name(name) or name:find("/", 1, true) then error("Unsafe legacy lockfile package", 0) end end
        old.legacy = true; return old
    end
    local lock, current, seen = { packages = {} }, nil, {}
    for line in text:gmatch("[^\r\n]+") do
        if line:match("^%s*$") or line:match("^%s*#") then continue end
        local quoted = line:match("^%[packages%.(\".*\")%]$")
        if quoted then
            local name = Json.decode(quoted)
            if type(name) ~= "string" or lock.packages[name] then error("Duplicate/unsafe locked package", 0) end
            current = {}; lock.packages[name] = current; seen = {}
        else
            local key, value = line:match("^([%w_]+)%s*=%s*(.+)$")
            if not key or seen[key] then error("Malformed or duplicate lockfile field", 0) end
            seen[key] = true
            local decoded = Json.decode(value, 4 * 1024 * 1024)
            if key == "registries" or key == "references" or key == "roots" or key == "requirements" or key == "dependencies" then if type(decoded) ~= "string" then error("Invalid locked dependency map", 0) end; decoded = Json.decode(decoded) end
            if current then
                if not table.find(fields, key) then error("Unknown lockfile package field: " .. key, 0) end
                current[key] = decoded
            else
                if key ~= "lock_version" and key ~= "roots" and key ~= "registries" and key ~= "references" and key ~= "defaultRegistry" then error("Unknown lockfile header", 0) end
                lock[key] = decoded
            end
        end
    end
    return Lockfile.validate(lock)
end
function Lockfile.save(directory, lock) fs.writeSync(path.join(directory, "xtpkg.lock"), Lockfile.render(lock)) end
return Lockfile

local Util = require("./Util")
local Json = require("./Json")
local SemVer = require("./SemVer")
local Source = require("./Source")
local Cache = require("./Cache")
local Client = require("../registry/Client")
local Config = require("./Config")
local Identity = require("../registry/Identity")
local Resolver = {}
function Resolver.resolve(directory, manifest, options)
    options = table.clone(options or {})
    local context = options.context or Config.context(manifest)
    local default = options.registry and Config.validateRegistry(options.registry) or context.default
    -- A graph with only qualified roots has no implicit registry. Keep its
    -- lock reproducible even when the caller's machine default changes.
    if not (manifest.registries and manifest.registries.default) then
        local bare = false
        for request in pairs(manifest.dependencies) do
            if not request:find(":", 1, true) then bare = true; break end
        end
        if not bare then default = Identity.official end
    end
    local pool, localMemo, gitMemo = Client.pool(options), {}, {}
    local previousByKey = {}
    if options.previous then
        for _, package in pairs(options.previous.packages) do
            previousByKey[Identity.key(package.name, package.registry, default)] = package
        end
    end
    local attempts, lastFailure = 0, "No solution"
    local function registry(base)
        if options.client and base == default then return options.client end
        return pool(base)
    end
    local function special(name, requirement)
        local spec = requirement.spec
        if Util.pathSpec(spec) then
            local location = Util.localPath(requirement.base, spec)
            if options.offline or options.frozen then
                local p = options.previous and options.previous.packages[name]
                if p and p.source == "path:" .. location then Source.obtain(p, options); return p end
                error("Offline resolution needs a previously locked local snapshot for " .. name, 0)
            end
            if not localMemo[location] then
                local snapshot = Source.localSnapshot(location); local m = Source.validate(snapshot)
                local p = { name = m.package.name, version = m.package.version, source = "path:" .. location, revision = snapshot.integrity, integrity = snapshot.integrity, entry = m.package.entry, requirements = m.dependencies, registries = m.registries, dependencies = {}, base = location }
                Cache.write("packages", Cache.packageKey(p), snapshot); localMemo[location] = p
            end
            local p = localMemo[location]
            if p.name ~= name then error("Dependency identity mismatch: requested " .. name .. ", found " .. p.name, 0) end
            return p
        end
        if spec:sub(1, 4) == "git+" then
            if not options["allow-git"] then error("External Git dependencies require --allow-git (only immutable HTTPS commits are supported)", 0) end
            if not gitMemo[spec] then
                local url, revision = spec:match("^git%+(.+)#([0-9a-f]+)$")
                if options.offline then
                    local p = options.previous and options.previous.packages[name]
                    if p and p.source == "git+" .. url and p.revision == revision then Source.obtain(p, options); gitMemo[spec] = p
                    else error("Offline Git dependency is not locked/cached: " .. name, 0) end
                else
                    local snapshot = Source.gitSnapshot(url, revision, Cache.root(true), false); local m = Source.validate(snapshot)
                    Identity.mappings(m.registries, false, true)
                    gitMemo[spec] = { name = m.package.name, version = m.package.version, source = "git+" .. url, revision = revision, integrity = snapshot.integrity, entry = m.package.entry, requirements = m.dependencies, registries = m.registries, dependencies = {}, external = true }
                    Cache.write("packages", Cache.packageKey(gitMemo[spec]), snapshot)
                end
            end
            if gitMemo[spec].name ~= name then error("Git dependency identity mismatch: " .. name, 0) end
            return gitMemo[spec]
        end
        return nil
    end
    local function fits(p, requirements)
        for _, r in ipairs(requirements) do
            if Util.pathSpec(r.spec) then
                if p.source ~= "path:" .. Util.localPath(r.base, r.spec) then return false end
            elseif r.spec:sub(1, 4) == "git+" then
                if p.source .. "#" .. p.revision ~= r.spec then return false end
            elseif p.registry ~= r.registry or not SemVer.satisfies(p.version, r.spec) then return false end
        end
        return true
    end
    local function candidates(key, requirements)
        local name, base = requirements[1].name, requirements[1].registry
        local selected
        for _, r in ipairs(requirements) do
            local p = special(name, r)
            if p then selected = p; break end
        end
        if selected then return fits(selected, requirements) and { selected } or {} end
        local data = registry(base):package(name); local versions = SemVer.sort(Util.keys(data.versions)); local list = {}
        for _, version in ipairs(versions) do
            local v = data.versions[version]
            local p = {
                name = name, version = version, registry = base, registries = v.registries,
                source = "git+" .. v.source.url, revision = v.source.revision, integrity = v.integrity,
                entry = v.entry, requirements = v.dependencies, dependencies = {},
                localSource = not Util.url(v.source.url) and true or nil,
            }
            if fits(p, requirements) then table.insert(list, p) end
        end
        local previous = previousByKey[key]
        if previous and previous.registry == base then
            for i, p in ipairs(list) do
                if p.version == previous.version then
                    if p.source ~= previous.source or p.revision ~= previous.revision
                        or (p.integrity and p.integrity ~= previous.integrity)
                        or (p.entry and p.entry ~= previous.entry)
                        or Json.encode(p.requirements) ~= Json.encode(previous.requirements)
                        or Json.encode(p.registries or {}) ~= Json.encode(previous.registries or {}) then
                        error("Registry changed a locked immutable release: " .. name .. "@" .. p.version, 0)
                    end
                    p.integrity = previous.integrity
                    if options.update ~= true and options.update ~= key then table.remove(list, i); table.insert(list, 1, p) end
                    break
                end
            end
        end
        return list
    end
    local function explain(name, requirements)
        local first = requirements[1]
        if first.registry and name ~= first.name then name = first.name .. " from " .. first.registry end
        local lines = { "Unable to resolve " .. name .. ": no version/source satisfies all requirements." }
        for _, r in ipairs(requirements) do table.insert(lines, "  " .. r.chain) end
        return table.concat(lines, "\n")
    end
    local function cycle(assigned)
        local visiting, done = {}, {}
        local function visit(name, chain, depth)
            if depth > 128 then return "Dependency depth exceeds 128" end
            if visiting[name] then return "Circular dependency: " .. chain .. " -> " .. name end
            if done[name] then return nil end
            visiting[name] = true
            for _, child in ipairs(Util.keys(assigned[name].references)) do
                local err = visit(assigned[name].references[child], chain .. " -> " .. name, depth + 1); if err then return err end
            end
            visiting[name] = nil; done[name] = true; return nil
        end
        for _, name in ipairs(Util.keys(assigned)) do local err = visit(name, manifest.package.name, 0); if err then return err end end
        return nil
    end
    local function constrain(constraints, request, spec, parent, chain)
        local mappings = if parent then parent.registries else context.aliases
        local name, base = Identity.resolve(request, mappings, (parent and parent.registry) or default)
        if Util.pathSpec(spec) or spec:sub(1, 4) == "git+" then base = nil end
        local key = Identity.key(name, base, default)
        local rs = constraints[key] or {}
        if #rs >= 256 then error("Too many dependency constraints", 0) end
        table.insert(rs, { name = name, registry = base, spec = spec, base = (parent and parent.base) or directory,
            chain = chain .. " -> " .. request .. "@" .. spec })
        constraints[key] = rs
        return key
    end

    local solve
    solve = function(assigned, constraints, depth)
        attempts += 1
        if attempts > 10000 or depth > 256 then error("Dependency resolution exceeded work limit (10000 attempts / 256 packages)", 0) end
        local pending
        for _, name in ipairs(Util.keys(constraints)) do
            if assigned[name] then if not fits(assigned[name], constraints[name]) then lastFailure = explain(name, constraints[name]); return nil end
            elseif not pending then pending = name end
        end
        if not pending then local err = cycle(assigned); if err then lastFailure = err; return nil end; return assigned end
        local ok, choices = pcall(candidates, pending, constraints[pending])
        if not ok then lastFailure = tostring(choices) .. "\n  " .. constraints[pending][1].chain; return nil end
        if #choices == 0 then lastFailure = explain(pending, constraints[pending]); return nil end
        for _, choice in ipairs(choices) do
            local nextAssigned, nextConstraints = table.clone(assigned), {}
            for name, rs in pairs(constraints) do nextConstraints[name] = table.clone(rs) end
            local node = table.clone(choice)
            node.references = {}
            nextAssigned[pending] = node
            for _, child in ipairs(Util.keys(choice.requirements)) do
                node.references[child] = constrain(nextConstraints, child, choice.requirements[child], choice, constraints[pending][1].chain)
            end
            local solution = solve(nextAssigned, nextConstraints, depth + 1)
            if solution then return solution end
        end
        return nil
    end
    local constraints, roots, bindings = {}, {}, {}
    for _, request in ipairs(Util.keys(manifest.dependencies)) do
        local _, alias = Identity.split(request)
        roots[request] = constrain(constraints, request, manifest.dependencies[request], nil, manifest.package.name)
        if alias then bindings[alias] = context.aliases[alias] end
    end
    if type(options.update) == "string" then options.update = roots[options.update] end
    local solution = solve({}, constraints, 0)
    if not solution then error(lastFailure, 0) end
    local multi = next(bindings) ~= nil or (manifest.registries and manifest.registries.default ~= nil)
    for key, p in pairs(solution) do
        p.dependencies = {}
        for name, target in pairs(p.references) do p.dependencies[name] = solution[target].version end
        if p.registries and not next(p.registries) then p.registries = nil end
        if p.registries or key ~= p.name then multi = true end
        p.base = nil
    end
    local lock = { lock_version = if multi then 3 else 2, roots = table.clone(manifest.dependencies), packages = solution }
    if multi then
        lock.defaultRegistry, lock.registries, lock.references = default, bindings, roots
    else
        for _, p in pairs(solution) do p.references = nil end
    end
    return lock
end
function Resolver.isPathSpec(specification) return Util.pathSpec(specification) end
return Resolver

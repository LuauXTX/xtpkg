-- A strict scalar TOML reader for XTPKG's supported sections. Other
-- sections are preserved byte-for-byte when dependency declarations change.
local Json = require("./Json")
local Toml = {}
function Toml.quote(s) return Json.encode(s) end
local function uncomment(line)
    local quote, escaped = nil, false
    for i = 1, #line do
        local c = line:sub(i, i)
        if quote then
            if quote == '"' and c == "\\" and not escaped then escaped = true
            elseif c == quote and not escaped then quote = nil
            else escaped = false end
        elseif c == '"' or c == "'" then quote = c
        elseif c == "#" then return line:sub(1, i - 1) end
    end
    return line
end
local function scalar(s)
    s = s:match("^%s*(.-)%s*$")
    if s:sub(1, 1) == '"' then
        local value = Json.decode(s, 65536)
        assert(type(value) == "string", "Expected TOML string"); return value
    end
    if s:sub(1, 1) == "'" and s:sub(-1) == "'" and not s:sub(2, -2):find("'", 1, true) then return s:sub(2, -2) end
    if s == "true" then return true elseif s == "false" then return false end
    if s:match("^%-?%d+$") then return tonumber(s) end
    error("Unsupported or malformed TOML value: " .. s .. ". Use quoted strings in package, dependencies, and scripts.", 0)
end
function Toml.decode(text)
    assert(#text <= 1024 * 1024, "xtpkg.toml exceeds size limit")
    local result, section, seen = {}, nil, {}
    for raw in (text .. "\n"):gmatch("(.-)\r?\n") do
        local line = uncomment(raw):match("^%s*(.-)%s*$")
        if line == "" then continue end
        if line:sub(1, 1) == "[" then
            section = line:match("^%[([%w_.-]+)%]$")
            if not section then error("Unsupported or malformed TOML table header: " .. line, 0) end
            if seen[section] then error("Duplicate TOML table: " .. section, 0) end
            seen[section] = true
            if section == "package" or section == "dependencies" or section == "scripts" or section == "registries" or section == "bin" then result[section] = {} end
        elseif section == "package" or section == "dependencies" or section == "scripts" or section == "registries" or section == "bin" then
            local k, v = line:match('^("[^"\r\n]+")%s*=%s*(.+)$')
            if not k then k, v = line:match("^('[^'\r\n]+')%s*=%s*(.+)$") end
            if not k then k, v = line:match("^([%w_-]+)%s*=%s*(.+)$") end
            if not k then error("Malformed TOML declaration: " .. line, 0) end
            if k:sub(1, 1) == '"' or k:sub(1, 1) == "'" then k = scalar(k) end
            if result[section][k] ~= nil then error("Duplicate TOML key: " .. k, 0) end
            result[section][k] = scalar(v)
        elseif not section then error("Manifest values must be inside a table", 0) end
    end
    return result
end
-- Patch just the requested keys, retaining comments, whitespace, quote style
-- on unchanged lines, and the original line endings of unrelated sections.
local function patch(text, section, values)
    local eol = text:find("\r\n", 1, true) and "\r\n" or "\n"
    local out, pending, inside, found = {}, table.clone(values), false, false
    local function emit()
        local keys = {}
        for key in pairs(pending) do table.insert(keys, key) end
        table.sort(keys)
        for _, key in ipairs(keys) do
            if #out > 0 and not out[#out]:match("\n$") then table.insert(out, eol) end
            table.insert(out, Toml.quote(key) .. " = " .. Toml.quote(pending[key]) .. eol)
        end
    end
    for raw, ending in text:gmatch("([^\r\n]*)(\r?\n?)") do
        if raw == "" and ending == "" then continue end
        local body = uncomment(raw)
        local header = body:match("^%s*%[([%w_.-]+)%]%s*$")
        if header then
            if inside then emit() end
            inside = header == section
            found = found or inside
        elseif inside and body:find("%S") then
            local prefix, key, value = body:match("^(%s*(%S-)%s*=%s*)(.-)%s*$")
            if key:match("^[\"']") then key = scalar(key) end
            if not pending[key] then
                if #body == #raw then continue end
                raw = raw:match("^%s*") .. raw:sub(#body + 1)
            elseif scalar(value) ~= pending[key] then
                raw = prefix .. Toml.quote(pending[key]) .. raw:sub(#prefix + #value + 1)
            end
            pending[key] = nil
        end
        table.insert(out, raw .. ending)
    end
    if inside then emit()
    elseif not found and next(pending) then
        table.insert(out, eol .. "[" .. section .. "]" .. eol)
        emit()
    end
    return table.concat(out)
end

function Toml.dependencies(text, dependencies, registries)
    local result = patch(text, "dependencies", dependencies)
    if registries then result = patch(result, "registries", registries) end
    return result
end
return Toml

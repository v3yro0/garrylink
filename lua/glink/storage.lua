local Storage = {}
local maxBytes = 1024 * 1024
Storage.maxServers = 500
Storage.themes = {"Aero Blue", "Aero Silver", "Classic 2008", "Midnight"}
Storage.keys = {"F5", "F6", "F7", "F8"}
Storage.defaults = {
    reconnect = true, interpolation = true, clientAddons = true, restore = true,
    approve = true, debug = false, sound = false, key = "F6", inspector = "F7",
    opacity = 78, theme = "Aero Blue"
}

local function text(value, limit)
    if type(value) ~= "string" then return "" end
    return string.Trim((value:gsub("%c", " "))):sub(1, limit)
end

function Storage.endpoint(address, port)
    if type(address) ~= "string" or #address == 0 or #address > 253 then return false end
    if type(port) ~= "number" or port % 1 ~= 0 or port < 1 or port > 65535 then return false end
    if address:match("^%[.*:.*%]$") then address = address:sub(2, -2) end
    if address == "" then return false end
    if address:find(":", 1, true) then
        -- Unbracketed IPv6 literals. Validate the count and placement of hextets.
        if address:find("[^%x:]") or address:find(":::", 1, true) then return false end
        local split = address:find("::", 1, true)
        if split and address:find("::", split + 2, true) then return false end
        if not split and (address:sub(1, 1) == ":" or address:sub(-1) == ":") then return false end
        local count = 0
        for part in address:gmatch("[^:]+") do
            if #part > 4 then return false end
            count = count + 1
        end
        return (split ~= nil and count < 8) or (split == nil and count == 8)
    end
    if address:find("%.%.") or address:sub(1, 1) == "." then return false end
    if address:match("^[%d%.]+$") then
        local count = 0
        for part in address:gmatch("[^.]+") do
            if #part > 3 or tonumber(part) > 255 or (#part > 1 and part:sub(1, 1) == "0") then return false end
            count = count + 1
        end
        return count == 4 and address:sub(-1) ~= "."
    end
    for part in address:gmatch("[^.]+") do
        if #part > 63 or not part:match("^[%w%-]+$") or part:sub(1, 1) == "-" or part:sub(-1) == "-" then
            return false
        end
    end
    return address:match("^%w") ~= nil
end

function Storage.server(raw)
    if type(raw) ~= "table" then return nil end
    if type(raw.name) ~= "string" or type(raw.address) ~= "string" then return nil end
    local name, address = text(raw.name, 100), string.Trim(raw.address)
    if address:match("^%[.*:.*%]$") then address = address:sub(2, -2) end
    local port = tonumber(raw.port)
    if name == "" or not Storage.endpoint(address, port) then return nil end
    local id = text(raw.id, 64)
    if id == "" then id = util.SHA256(address .. "|" .. port .. "|" .. SysTime() .. "|" .. math.random()) end
    local icon = text(raw.icon, 96)
    if not icon:match("^icon16/[%w_%-]+%.png$") then icon = "" end
    local last = raw.last_connected
    if type(last) ~= "number" or last % 1 ~= 0 or last < 0 or last > 253402300799 then last = nil end
    return {
        name = name, address = address, port = port, description = text(raw.description, 500),
        origin = type(raw.origin) == "string" and #raw.origin <= 512 and raw.origin:match("^https://") and raw.origin or nil,
        listingId = type(raw.listingId) == "string" and #raw.listingId == 64 and raw.listingId:match("^%x+$") or nil,
        id = id, icon = icon, favorite = raw.favorite == true, last_connected = last
    }
end

function Storage.formatAddress(address, port)
    if address:find(":", 1, true) then return "[" .. address .. "]:" .. port end
    return address .. ":" .. port
end

local function jsonArray(raw)
    if type(raw) ~= "table" or #raw > Storage.maxServers then return false end
    for key in pairs(raw) do
        if type(key) ~= "number" or key % 1 ~= 0 or key < 1 or key > #raw then return false end
    end
    return true
end

function Storage.servers(raw, strict)
    if not jsonArray(raw) then return nil end
    local servers, ids = {}, {}
    for i = 1, #raw do
        local server = Storage.server(raw[i])
        if server and not ids[server.id] then
            servers[#servers + 1] = server
            ids[server.id] = true
        elseif strict then
            return nil
        end
    end
    return servers
end

function Storage.settings(raw)
    local result = table.Copy(Storage.defaults)
    if type(raw) ~= "table" then return result end
    for key, value in pairs(result) do
        if type(value) == "boolean" and type(raw[key]) == "boolean" then result[key] = raw[key] end
    end
    if type(raw.opacity) == "number" and raw.opacity == raw.opacity then
        result.opacity = math.Clamp(math.floor(raw.opacity + .5), 25, 100)
    end
    if table.HasValue(Storage.themes, raw.theme) then result.theme = raw.theme end
    if table.HasValue(Storage.keys, raw.key) then result.key = raw.key end
    if table.HasValue(Storage.keys, raw.inspector) and raw.inspector ~= result.key then
        result.inspector = raw.inspector
    elseif result.key == result.inspector then
        result.inspector = "F6"
    end
    return result
end

function Storage.fingerprint(raw)
    if type(raw) ~= "string" then return nil end
    if string.Trim(raw) == "" then return "" end
    local hex = raw:gsub("[%s:%-]", ""):upper()
    return #hex == 64 and hex:match("^%x+$") or nil
end

function Storage.decode(raw)
    if type(raw) ~= "string" or #raw > maxBytes then return nil end
    return util.JSONToTable(raw)
end

function Storage.read(name)
    local path = "glink/" .. name .. ".json"
    local recover = "glink/" .. name .. ".previous.json"
    if not file.Exists(path, "DATA") and file.Exists(recover, "DATA") then
        file.Rename(recover, path)
    end
    if not file.Exists(path, "DATA") then return nil, file.Exists(recover, "DATA") end
    local size = file.Size(path, "DATA")
    if size < 0 or size > maxBytes then return nil, true end
    local data = Storage.decode(file.Read(path, "DATA"))
    return data, data == nil
end

function Storage.write(name, value)
    local path = "glink/" .. name .. ".json"
    local temp = "glink/" .. name .. ".pending.json"
    local previous = "glink/" .. name .. ".previous.json"
    local data = util.TableToJSON(value, true)
    if not data or #data > maxBytes then return false end
    file.CreateDir("glink")
    if not file.Write(temp, data) or file.Read(temp, "DATA") ~= data then return false end

    local exists = file.Exists(path, "DATA")
    if exists then
        if file.Exists(previous, "DATA") and not file.Delete(previous) then return false end
        if not file.Rename(path, previous) then return false end
    end
    if not file.Rename(temp, path) then
        if exists then file.Rename(previous, path) end
        return false
    end
    if exists then file.Delete(previous) end
    return true
end

return Storage

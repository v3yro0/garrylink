local Storage = include("glink/storage.lua")
local Launcher = include("glink/launcher.lua")
local Session = {Launcher = Launcher}
local pending, active, latest, activeLease, waiting, transfer
local nextRead = 0
local lastRead = 0

local function readBridge()
    local data = Storage.read("bridge/state")
    if type(data) ~= "table" or type(data.time) ~= "number" or math.abs(os.time() - data.time) > 9 or
        type(data.lease) ~= "string" or #data.lease ~= 64 or type(data.state) ~= "table" then return nil end
    return data
end

local function toBinary(hex)
    return (hex:gsub("%x%x", function(pair) return string.char(tonumber(pair, 16)) end))
end

local function hmac(password, nonce)
    if #password > 64 then password = toBinary(util.SHA256(password)) end
    local inner, outer = {}, {}
    for i = 1, 64 do
        local byte = password:byte(i) or 0
        inner[i] = string.char(bit.bxor(byte, 0x36))
        outer[i] = string.char(bit.bxor(byte, 0x5c))
    end
    return util.SHA256(table.concat(outer) .. toBinary(util.SHA256(table.concat(inner) .. nonce)))
end

function Session.BridgeReady()
    local bridge=readBridge()
    return bridge~=nil and bridge.securityPolicy==1
end

function Session.BridgeLease()
    local bridge = readBridge()
    return bridge and bridge.securityPolicy==1 and bridge.lease or nil
end

function Session.State() return latest end
function Session.Busy() return pending ~= nil or waiting ~= nil end
function Session.Connected() return active ~= nil end
function Session.EnsureBridge(complete) Launcher.Ensure("bridge", Session.BridgeReady, complete) end
function Session.BridgeStatus()
    local bridge = readBridge()
    if bridge and (bridge.securityPolicy ~= 1 or bridge.tlsPolicy ~= 2 or bridge.worldPolicy ~= 2) then return "An older Bridge is running. Close it and reopen GLink after updating." end
    return bridge and "GLink Bridge is ready." or Launcher.Status("bridge")
end
function Session.Stage()
    if waiting then
        return Launcher.Status("bridge"):find("Checking", 1, true) and "bridge_ready" or "starting_bridge"
    end
    return pending and pending.stage or latest and latest.stage
end
local function write(lease, action, params, complete)
    params.lease = lease
    params.id = util.SHA256(lease .. "|" .. SysTime() .. "|" .. math.random())
    params.action = action
    if not Storage.write("bridge/request", params) then return false end
    pending = {id = params.id, lease = lease, action = action, start = SysTime(), complete = complete,
        stage = action == "join" and "authenticating" or "connecting"}
    return true
end

function Session.Start(action, values, complete)
    if pending or waiting or active then return false, "Disconnect from the current session first." end
    local bridge = readBridge()
    if not bridge then
        local ticket = {}
        waiting = ticket
        Session.EnsureBridge(function(ready, problem)
            if waiting ~= ticket then return end
            waiting = nil
            if not ready then complete(false, {error = problem, stage = "bridge_ready"}); return end
            local ok, reason = Session.Start(action, values, complete)
            if not ok then complete(false, {error = reason, stage = "bridge_ready"}) end
        end)
        return true
    end
    if bridge.securityPolicy ~= 1 or bridge.tlsPolicy ~= 2 or bridge.worldPolicy ~= 2 then
        return false, "An older GLink Bridge is running. Close it and reopen GLink, or sign out and back in after updating."
    end
    latest = nil
    if not write(bridge.lease, action, {
        host = values.address, port = values.port, pin = values.pin, adapter = values.adapter, reconnect = values.reconnect,
        origin = values.origin, listingId = values.listingId, retryOf = values.retryOf,
        localIdentity = values.localIdentity or values.localHost
    }, complete) then
        return false, "GLink could not send the local connection request."
    end
    if action == "begin" then
        pending.localHost = values.localHost or values.localIdentity
        pending.password, pending.nickname = values.password, values.nickname
    end
    return true
end

function Session.SendChat(message, complete)
    local state = latest
    if pending or not active or not state or state.reconnecting then return false end
    return write(activeLease, "chat", {text = message}, complete)
end

function Session.DownloadContent(digest, complete)
    if pending or not active or not latest or latest.reconnecting or not Storage.fingerprint(digest) or #digest ~= 64 then return false end
    return write(activeLease, "content", {text=digest}, complete)
end

function Session.ApproveWorkshop(id,complete)
    if pending or not active or type(id)~="string" or #id>20 or not id:match("^[1-9]%d*$") then return false end
    return write(activeLease,"workshop",{text=id},complete)
end

function Session.Disconnect(complete)
    waiting, transfer = nil, nil
    file.Delete("glink/map-transfer.json")
    file.Delete("glink/map-transfer.previous.json")
    local bridge = readBridge()
    local lease = pending and pending.lease or activeLease
    if not lease or not bridge or bridge.lease ~= lease then
        pending, active, activeLease, latest = nil, nil, nil, nil
        if complete then complete(true) end
        return true
    end
    return write(bridge.lease, "disconnect", {}, complete)
end

function Session.PrepareMap(map)
    local event = {map = map, id = active, sessionId = latest and latest.sessionId, lease = activeLease, time = os.time()}
    if not active or not event.sessionId or not Storage.write("map-transfer", event) then return false end
    transfer = event
    return true
end

function Session.ResumeMap(event)
    local bridge = readBridge()
    if not bridge or bridge.securityPolicy~=1 or bridge.lease ~= event.lease or bridge.state.sessionId ~= event.sessionId or
        bridge.state.id ~= event.id or bridge.state.phase ~= "connected" or
        not bridge.state.status or bridge.state.status.worldMap ~= event.map then return false end
    active, activeLease, latest = event.id, bridge.lease, bridge.state
    file.Delete("glink/map-transfer.json")
    file.Delete("glink/map-transfer.previous.json")
    return true
end

local function clearCommand()
    if file.Exists("glink/bridge/request.json", "DATA") then file.Delete("glink/bridge/request.json") end
end

local function finish(request, success, state)
    pending = nil
    if request.complete then request.complete(success, state) end
end

hook.Add("Think", "GLink.BridgeSession", function()
    local now = SysTime()
    if not pending and not active then return end
    if now < nextRead then return end
    nextRead = now + .25
    local bridge = readBridge()
    local state = bridge and bridge.state
    if bridge then lastRead = now end
    if not bridge and now - lastRead < 2 then return end

    if pending then
        local request = pending
        local waitingForApproval=request.action=="begin" or request.action=="test" or request.action=="content" or
            request.action=="workshop" or request.action=="chat"
        if not bridge or bridge.lease ~= request.lease or
            (state.id ~= request.id or state.phase == "progress") and now - request.start > (waitingForApproval and 75 or 13) then
            local reason = not bridge and "GLink Bridge stopped responding." or "The connection request expired."
            active, activeLease, latest = nil, nil, nil
            finish(request, false, {error = reason, stage = request.stage})
            return
        end
        if state.id ~= request.id then return end
        request.stage = state.stage or request.stage
        if state.phase == "progress" then return end
        clearCommand()
        latest = state
        if request.action == "begin" and state.phase == "challenge" then
            local challenge = state.challenge
            local nonce = challenge and challenge.nonce
            if type(nonce) ~= "string" or #nonce ~= 64 or not nonce:match("^%x+$") then
                finish(request, false, {error = "Invalid authorization challenge.", stage = "authenticating"})
                return
            end
            local proof
            if not request.localHost and challenge.passwordRequired and request.password == "" then
                finish(request, false, {error = "The server requires a session password.", stage = "authenticating"})
                return
            end
            if not request.localHost and challenge.passwordRequired then proof = hmac(request.password, nonce) end

            if not write(request.lease, "join", {
                parent = request.id, nickname = request.nickname, proof = proof
            }, request.complete) then
                finish(request, false, {error = "GLink could not send the authorization proof."})
            end
        elseif (request.action == "join" or request.action == "chat" or request.action == "content" or request.action == "workshop") and state.phase == "connected" then
            active, activeLease = state.id, request.lease
            finish(request, type(state.error) ~= "string", state)
        elseif request.action == "test" and state.phase == "tested" then
            finish(request, true, state)
        elseif request.action == "disconnect" and state.phase == "idle" then
            active, activeLease = nil, nil
            finish(request, true, state)
        else
            active, activeLease = nil, nil
            finish(request, false, state)
        end
        return
    end

    if bridge and bridge.lease == activeLease and state.id == active and state.phase == "connected" then
        latest = state
    else
        local message = state and state.error or "The compatible session went away."
        active, activeLease, latest = nil, nil, nil
        hook.Run("GLinkSessionLost", message)
    end
end)

hook.Add("ShutDown", "GLink.CloseBridgeSession", function()
    if transfer and os.time() - transfer.time < 15 then return end
    if active or pending then Session.Disconnect() end
end)

return Session

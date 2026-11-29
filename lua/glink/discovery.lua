local Storage = include("glink/storage.lua")
local Discovery = {}
local pending

function Discovery.Request(session, action, options, done)
    if pending then return false, "A discovery request is already running." end
    local lease = session.BridgeLease()
    if not lease then
        pending = true
        session.EnsureBridge(function(ready, problem)
            pending = nil
            if not ready then done({error = problem}); return end
            local ok, reason = Discovery.Request(session, action, options, done)
            if not ok then done({error = reason}) end
        end)
        return true
    end
    local id = util.SHA256(lease .. "|discover|" .. SysTime() .. "|" .. math.random())
    options.id = id
    options.lease = lease
    options.action = action
    if not Storage.write("bridge/discovery-request", options) then
        return false, "Could not send the discovery request to GLink Bridge."
    end
    pending = true
    local started = SysTime()
    timer.Create("GLink.DiscoveryResponse", .25, 0, function()
        local response = Storage.read("bridge/discovery")
        if type(response) == "table" and response.id == id and response.lease == lease then
            timer.Remove("GLink.DiscoveryResponse")
            pending = nil
            file.Delete("glink/bridge/discovery-request.json")
            done(response)
        elseif SysTime() - started > 75 then
            timer.Remove("GLink.DiscoveryResponse")
            pending = nil
            done({error = "Discovery timed out."})
        end
    end)
    return true
end

return Discovery

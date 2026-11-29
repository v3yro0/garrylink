-- Exercise the real Hosting Manager from a disposable client addon.
local data = "glink/hosting/state.json"
local report = "glink_host_ui_smoke.txt"
local results = {}

local function record(ok, name)
    results[#results + 1] = (ok and "PASS " or "FAIL ") .. name
    file.Write(report, table.concat(results, "\n"))
end

local function find(node, test)
    if not IsValid(node) then return end
    if test(node) then return node end
    for _, child in ipairs(node:GetChildren()) do
        local match = find(child, test)
        if match then return match end
    end
end

local function button(parent, label)
    local item = find(parent, function(node) return node.DoClick and node.GetText and node:GetText() == label end)
    assert(IsValid(item), "Missing button " .. label)
    return item
end

local function entry(parent, label)
    local item = find(parent, function(node) return node:GetName() == label and node.GetValue end)
    assert(IsValid(item), "Missing input " .. label)
    return item
end

local function show()
    return find(vgui.GetWorldPanel(), function(node) return node:GetName() == "Add Server" and node:IsVisible() end)
end

local function read()
    local raw = file.Read(data, "DATA")
    return raw and util.JSONToTable(raw)
end

hook.Add("InitPostEntity", "GLink.HostingSmoke", function()
    timer.Simple(2, function()
        local ui = GLinkUI
        local window, pinned, startedRequest, restartedRequest
        local seed = read()
        assert(seed and seed.passwordSet, "Test profile was not initialized")
        local started = SysTime()
        local stage = 1
        local function run()
            if stage == 1 then
                for _, page in ipairs({"Home", "LAN", "Internet"}) do
                    ui.Open(page)
                    assert(IsValid(button(ui.body, "Add Server")))
                end
                button(ui.body, "Add Server"):DoClick()
                window = show()
                assert(IsValid(window))
                record(true, "Add Server opens from the browser and is present on all three tabs")
                return
            end
            if stage == 2 then
                entry(window, "Server name"):SetText("GLink in-game host fixture")
                entry(window, "Server description"):SetText("Disposable hosting smoke test")
                entry(window, "Port"):SetText("27996")
                entry(window, "Maximum players"):SetText("3")
                local start = button(window, "Start Server")
                assert(start:IsEnabled())
                start:DoClick()
                return
            end
            local state = read()
            if not state or state.busy then return false end
            if state.error then error(state.error) end
            if stage == 3 then
                if state.phase ~= "Running" or not state.players or not button(window, "Restart Server"):IsEnabled() then return false end
                assert(state.port == 27996 and state.config.name == "GLink in-game host fixture")
                assert(state.config.description == "Disposable hosting smoke test" and state.config.maxPlayers == 3)
                assert(state.players == 0 and state.log:find("Now listening", 1, true))
                assert(ui.LocalHostPin("127.0.0.1", 27996) == state.fingerprint)
                assert(button(window, "Copy Connection Address"):IsEnabled())
                pinned, startedRequest = state.fingerprint, state.lastRequest
                record(true, "In-game Start launched a TLS server with live console output and player count")
                button(window, "Restart Server"):DoClick()
                return
            end
            if stage == 4 then
                if state.phase ~= "Running" or state.lastRequest == startedRequest or not button(window, "Stop Server"):IsEnabled() then return false end
                assert(state.fingerprint == pinned)
                restartedRequest = state.lastRequest
                record(true, "In-game Restart reused the TLS fingerprint")
                button(window, "Stop Server"):DoClick()
                return
            end
            if state.phase ~= "Stopped" or state.lastRequest == restartedRequest then return false end
            assert(state.port == nil and state.fingerprint == nil)
            record(true, "In-game Stop acknowledged a clean shutdown")
            button(window, "Cancel"):DoClick()
            file.Write(report, table.concat(results, "\n") .. "\nFINISHED")
            timer.Remove("GLink.HostingSmoke")
        end

        timer.Create("GLink.HostingSmoke", .6, 0, function()
            local ok, result = xpcall(run, debug.traceback)
            if not ok or SysTime() - started > 60 then
                record(false, ok and ("Timed out at stage " .. stage) or tostring(result))
                timer.Remove("GLink.HostingSmoke")
            elseif result ~= false then stage = stage + 1 end
        end)
    end)
end)

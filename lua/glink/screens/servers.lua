return function(UI, C, Storage, open)
    local pages = UI.pages
    local themes = C.theme
    local session = UI.session
    local Maps = include("glink/maps.lua")
    local labels = {
        starting_bridge = "Starting bridge", bridge_ready = "Checking bridge readiness", approval = "Waiting for Windows approval",
        connecting = "Connecting to server over TCP", certificate = "Verifying TLS certificate",
        challenge = "Requesting GLink challenge", authenticating = "Authenticating session",
        checking_map = "Checking required map", loading_map = "Loading map",
        initializing = "Initializing session", syncing = "Synchronizing world",
        connected = "Connected", tested = "Endpoint verified"
    }
    local fractions = {starting_bridge = .1, bridge_ready = .2, connecting = .3, certificate = .4, challenge = .5,
        authenticating = .6, checking_map = .7, loading_map = .75, initializing = .8, syncing = .9, connected = 1, tested = 1}
    local syncPending

    local function failure(message, stage)
        syncPending = nil
        UI.sessionError, UI.sessionStage = message, stage
        UI.Log(message)
        UI.Show("ConnectionError")
    end

    local function copyDiagnostics()
        local endpoint = UI.diagnosticEndpoint
        local stage = UI.sessionStage or session.Stage()
        local lines = {
            "GLink " .. UI.version,
            "Endpoint: " .. (endpoint and Storage.formatAddress(endpoint.address, endpoint.port) or "Unavailable"),
            "Bridge: " .. (session.BridgeReady() and "Ready" or "Unavailable"),
            "Stage: " .. (labels[stage] or "Unavailable"),
            "Local map: " .. game.GetMap(),
            "Server map: " .. (UI.requiredMap or "Unavailable"),
            "Result: " .. (UI.sessionError or UI.sessionProgress or "In progress")
        }
        local state = session.State()
        if stage == "certificate" and state and state.phase == "error" and state.stage == stage then
            if state.expectedPin then lines[#lines+1] = "Expected SHA-256: " .. state.expectedPin end
            if state.presentedPin then lines[#lines+1] = "Certificate under review: " .. state.presentedPin end
        end
        SetClipboardText(table.concat(lines, "\n"))
        UI.Log("Connection diagnostics copied.")
    end

    local function initializeWorld()
        UI.sessionStage = "initializing"
        if UI.camera.Active() then UI.camera.Toggle() end
        local ok, problem = UI.world.Enter()
        if not ok then session.Disconnect(); failure(problem, "initializing"); return end
        UI.sessionStage, syncPending = "syncing", true
    end

    hook.Add("GLinkWorldReady", "GLink.ConnectionProgress", function()
        if not syncPending then return end
        syncPending, UI.sessionStage = nil, "connected"
        UI.Log("Shared world synchronized.")
        if UI.page == "ConnectionProgress" then
            UI.Show("Players")
            UI.window:SetVisible(false)
        end
    end)

    local function checkMap(state, verified)
        UI.sessionStage = "checking_map"
        local map = state.status.worldMap
        UI.requiredMap = Maps.Valid(map) and map or nil
        if not map then UI.sessionStage = "connected"; UI.Show("Players"); return end
        local problem
        if not Maps.Valid(map) then problem = "The server provided an invalid map name."
        elseif not Maps.Installed(map) then
            if UI.content then
                local sessionId = state.sessionId
                UI.content.Map(map,function(ok,message)
                    if not session.State() or session.State().sessionId ~= sessionId then return end
                    if ok then checkMap(state) else session.Disconnect(); failure(message,"checking_map") end
                end)
                return
            end
            problem = "Required map " .. map .. " is unavailable."
        elseif not game.SinglePlayer() then problem = "Open a single-player game before joining a synchronized GLink world." end
        if problem then session.Disconnect(); failure(problem, "checking_map"); return end
        if not verified and state.status.map then
            local manifest=state.status.map
            local path="maps/"..map..".bsp"
            if manifest.name ~= map or file.Size(path,"GAME")>256*1024*1024 then
                session.Disconnect(); failure("The map manifest is incompatible or exceeds the 256 MiB verification limit.","checking_map"); return
            end
            local function checked(_,_,code,bytes)
                if not session.State() or session.State().sessionId ~= state.sessionId then return end
                if code ~= FSASYNC_OK or not bytes or bytes:sub(1,4) ~= "VBSP" or util.SHA256(bytes):lower() ~= manifest.sha256:lower() then
                    session.Disconnect(); failure("The local BSP differs from the server map.","checking_map"); return
                end
                checkMap(state,true)
            end
            if file.AsyncRead(path,"GAME",checked) ~= FSASYNC_OK then session.Disconnect(); failure("Could not read the map for verification.","checking_map") end
            return
        end
        if game.GetMap() == map then initializeWorld(); return end
        if not session.PrepareMap(map) then
            session.Disconnect()
            failure("Could not preserve the session for map loading.", "loading_map")
            return
        end
        UI.sessionStage = "loading_map"
        timer.Create("GLink.MapChangeStart", 0, 1, function()
            if UI.sessionStage == "loading_map" then RunConsoleCommand("changelevel", map) end
        end)
        timer.Create("GLink.MapChangeTimeout", 12, 1, function()
            if UI.sessionStage ~= "loading_map" then return end
            session.Disconnect()
            failure("Garry's Mod did not start loading " .. map .. ".", "loading_map")
        end)
    end

    function UI.JoinHosted(report)
        local function begin()
            UI.sessionError, UI.sessionProgress, UI.sessionStage = nil, nil, nil
            UI.Open("ConnectionProgress")
            local ok, reason = session.Start("begin", {address="127.0.0.1", port=report.port, pin=report.fingerprint,
                nickname=string.sub(LocalPlayer():Nick(),1,32), localHost=true}, function(success, state)
                if success then checkMap(state) else failure(state.error or "Host join failed.", state.stage) end
            end)
            if not ok then failure(reason, "authenticating") end
        end
        if session.Connected() or session.Busy() then
            UI.world.Exit()
            session.Disconnect(function(ok) if ok then begin() end end)
        else begin() end
    end

    local event = Storage.read("map-transfer")
    if type(event) == "table" and Maps.Valid(event.map) and type(event.time) == "number" then
        local deadline = SysTime() + 8
        hook.Add("Think", "GLink.ResumeMap", function()
            if os.time() - event.time > 120 or SysTime() > deadline or game.GetMap() ~= event.map then
                hook.Remove("Think", "GLink.ResumeMap")
                if session.ResumeMap(event) then session.Disconnect()
                else
                    file.Delete("glink/map-transfer.json")
                    file.Delete("glink/map-transfer.previous.json")
                end
                failure("The game could not resume the pending GLink session after map loading.", "loading_map")
            elseif IsValid(LocalPlayer()) and session.ResumeMap(event) then
                hook.Remove("Think", "GLink.ResumeMap")
                UI.requiredMap = event.map
                UI.Open("ConnectionProgress")
                initializeWorld()
            end
        end)
    end

    hook.Add("GLinkWorldLost", "GLink.ConnectionSyncFailure", function()
        if syncPending then UI.sessionStage, syncPending = "syncing", nil end
    end)
    local iconChoices = {
        {"None", ""}, {"Server", "icon16/server.png"}, {"House", "icon16/house.png"},
        {"Star", "icon16/star.png"}, {"World", "icon16/world.png"}
    }

    local function save(servers, message)
        if UI.savedUnreadable or not Storage.write("servers", servers) then
            C.dialog("Save error", "GLink could not save the server list. Preserve or move an unreadable list before replacing it.",
                nil, "error")
            return false
        end
        UI.saved = servers
        UI.Log(message)
        UI.Show("Saved")
        return true
    end

    local function editServer(existing)
        local old = existing or {}
        local frame = C.window(existing and "Edit server" or "Add server", 510, 405, true)
        local scroll = C.scroll(frame)
        scroll:Dock(FILL)
        local form = scroll:GetCanvas()
        local name = C.entry(form, "Server name", old.name)
        local address = C.entry(form, "IP address or hostname", old.address)
        local port = C.entry(form, "Port", old.port or 27020, "numeric")
        local description = C.entry(form, "Description", old.description)
        local choices, icons, selected, icon = {}, {}, "None", old.icon or ""
        for _, item in ipairs(iconChoices) do
            choices[#choices + 1], icons[item[1]] = item[1], item[2]
            if item[2] == icon then selected = item[1] end
        end
        if icon ~= "" and selected == "None" then
            choices[#choices + 1], icons["Current icon"], selected = "Current icon", icon, "Current icon"
        end
        C.dropdown(form, "Server icon", choices, selected, function(next) icon = icons[next] end)
        local favorite = C.check(form, "Favorite", old.favorite)
        C.actions(form, {
            {"Save", function()
                local updated = Storage.server({
                    name = name:GetValue(), address = address:GetValue(), port = port:GetValue(),
                    description = description:GetValue(), id = old.id, icon = icon,
                    favorite = favorite:GetChecked(), last_connected = old.last_connected,
                    origin = old.address == address:GetValue() and tonumber(port:GetValue()) == old.port and old.origin or nil,
                    listingId = old.address == address:GetValue() and tonumber(port:GetValue()) == old.port and old.listingId or nil
                })
                if not updated then
                    C.dialog("Invalid server", "Enter a name, a valid IP address or hostname, and a port from 1 to 65535.", nil, "error")
                    return
                end
                local list, index = table.Copy(UI.saved)
                for i, item in ipairs(list) do if item.id == updated.id then index = i; break end end
                if #list >= Storage.maxServers and not index then
                    C.dialog("Server list full", "Remove a saved server before adding another.", nil, "warning")
                    return
                end
                list[index or #list + 1] = updated
                UI.savedSelection = updated.id
                if save(list, "Saved " .. updated.name .. ".") then frame:Close() end
            end, 100, true},
            {"Cancel", function() frame:Close() end, 90}
        })
    end

    local function direct(server)
        if server.listingId and server.origin then UI.OpenSavedListing(server); return end
        UI.direct = {address = server.address, port = server.port}
        UI.Show("Direct IP")
    end

    pages.Saved = function(parent)
        C.heading(parent, "Saved Servers")
        if UI.savedUnreadable then C.label(parent, "The saved server file could not be read.", nil, themes.error) end
        local search = C.entry(parent, "Search saved servers", "")
        local list = C.list(parent, {"Server", "Address", "Description"}, 225)
        local detail = C.panel(parent, 105)
        local icon = vgui.Create("DImage", detail)
        icon:SetPos(8, 8)
        icon:SetSize(16, 16)
        icon:SetVisible(false)
        detail:DockPadding(31, 7, 8, 5)
        local title = C.label(detail, "Select a server.")
        local description = C.label(detail, "", "GL.Small")
        local endpoint = C.label(detail, "", "GL.Small")
        local stats = C.label(detail, "", "GL.Small")
        local selected, rowActions, reorder

        local function selectRow(server)
            selected = server
            UI.savedSelection = server and server.id
            icon:SetVisible(server ~= nil and server.icon ~= "")
            if server and server.icon ~= "" then icon:SetImage(server.icon) end
            title:SetText(server and server.name or "Select a server.")
            description:SetText(server and server.description or "")
            endpoint:SetText(server and Storage.formatAddress(server.address, server.port) or "")
            stats:SetText(server and "Live server statistics unavailable." or "")
            rowActions[1]:SetEnabled(server ~= nil)
            rowActions[3]:SetEnabled(server ~= nil)
            rowActions[4]:SetEnabled(server ~= nil)
            local index = server and table.KeyFromValue(UI.saved, server)
            reorder[1]:SetEnabled(index ~= nil and index > 1)
            reorder[2]:SetEnabled(index ~= nil and index < #UI.saved)
        end

        local function move(offset)
            local list = table.Copy(UI.saved)
            local index = selected and table.KeyFromValue(UI.saved, selected)
            if not index or not list[index + offset] then return end
            list[index], list[index + offset] = list[index + offset], list[index]
            save(list, "Server order saved.")
        end

        rowActions = C.actions(parent, {
            {"Direct Connect", function() if selected then direct(selected) end end, 135, true},
            {"Add server", function() editServer() end, 102},
            {"Edit", function() if selected then editServer(selected) end end, 82},
            {"Delete", function()
                if not selected then return end
                local id, name = selected.id, selected.name
                C.dialog("Delete saved server", "Remove " .. name .. "?", function()
                    local replacement = {}
                    for _, server in ipairs(UI.saved) do
                        if server.id ~= id then replacement[#replacement + 1] = server end
                    end
                    save(replacement, "Removed " .. name .. ".")
                end, "warning")
            end, 82}
        })
        reorder = C.actions(parent, {
            {"Move up", function() move(-1) end, 93},
            {"Move down", function() move(1) end, 102},
            {"Import list", function()
                local frame = C.window("Import saved servers", 520, 330, true)
                local input = C.entry(frame, "Paste a JSON list exported by GLink.", "")
                input:SetMultiline(true)
                input:SetMaximumCharCount(1024 * 1024)
                input:SetTall(154)
                C.actions(frame, {{"Import", function()
                    local incoming = Storage.servers(Storage.decode(input:GetValue()), true)
                    if not incoming or #incoming == 0 then
                        C.dialog("Import error", "Supply a nonempty JSON list of valid GLink server entries.", nil, "error")
                        return
                    end
                    local combined, ids = table.Copy(UI.saved), {}
                    for _, server in ipairs(combined) do ids[server.id] = true end
                    for _, server in ipairs(incoming) do
                        if not ids[server.id] then combined[#combined + 1] = server end
                    end
                    if #combined > Storage.maxServers then
                        C.dialog("Import error", "The combined list would exceed " .. Storage.maxServers .. " entries.", nil, "error")
                        return
                    end
                    if save(combined, "Server list imported.") then frame:Close() end
                end, 100, true}})
            end, 102},
            {"Export list", function()
                local data = #UI.saved == 0 and "[]" or util.TableToJSON(UI.saved, true)
                if not data then return end
                SetClipboardText(data)
                UI.Log("Saved server JSON copied to the clipboard.")
            end, 102}
        })

        local function refresh()
            local query, remembered = search:GetValue():lower(), UI.savedSelection
            list:Clear()
            selectRow(nil)
            for _, server in ipairs(UI.saved) do
                local haystack = (server.name .. " " .. server.address .. " " .. server.description):lower()
                if haystack:find(query, 1, true) then
                    local line = C.line(list, server, server.name, Storage.formatAddress(server.address, server.port), server.description)
                    if server.id == remembered then list:SelectItem(line) end
                end
            end
        end
        list.OnRowSelected = function(_, _, line) selectRow(line.GLData) end
        list.DoDoubleClick = function(_, _, line) direct(line.GLData) end
        search.OnChange = refresh
        refresh()
    end

    pages["Direct IP"] = function(parent)
        C.heading(parent, "Direct Connect")
        local preset = UI.direct or {}
        local address = C.entry(parent, "IP address or hostname", preset.address)
        local port = C.entry(parent, "Port", preset.port or 27020, "numeric")
        local nickname = C.entry(parent, "Nickname", preset.nickname or (IsValid(LocalPlayer()) and LocalPlayer():Nick() or "Player"))
        local password = C.entry(parent, "Session password", "", "password")
        local pin = C.entry(parent, "Advanced: optional certificate SHA-256", preset.pin)
        C.label(parent, "Private LAN hosts ask for trust on first use. Public directory listings verify the server automatically.", "GL.Small")
        if preset.endpoints and #preset.endpoints > 1 then
            C.dropdown(parent, "LAN interface address", preset.endpoints, preset.address, function(value) address:SetText(value) end)
        end
        local connectionStatus = C.label(parent, "")

        local function go(action)
            local host, endpointPort = string.Trim(address:GetValue()), tonumber(port:GetValue())
            local name, cert = string.Trim(nickname:GetValue()), Storage.fingerprint(pin:GetValue())
            local secret = password:GetValue()
            if not Storage.endpoint(host, endpointPort) or (action == "begin" and (#name == 0 or #name > 32 or name:find("%c"))) or
                not cert or #secret > 256 then
                C.dialog("Invalid connection settings", "Check the address, port, nickname and certificate fingerprint.", nil, "error")
                return
            end
            local key = Storage.formatAddress(host:lower(), endpointPort)
            local listed = preset.listingId and preset.address:lower() == host:lower() and tonumber(preset.port) == endpointPort
            if preset.listingId and not listed then
                C.dialog("Directory endpoint changed", "This address differs from the selected public listing. Open it as a separate Direct Connect endpoint?", function()
                    UI.direct = {address=host, port=endpointPort, nickname=name}
                    UI.Show("Direct IP")
                end, "warning")
                return
            end
            local localPin = not listed and UI.LocalHostPin and UI.LocalHostPin(host, endpointPort)
            UI.direct = {address = host, port = endpointPort, nickname = name, adapter = preset.adapter,
                listingId = listed and preset.listingId or nil, origin = listed and preset.origin or nil}
            local values = table.Copy(UI.direct)
            values.pin = cert ~= "" and cert or localPin or ""
            if localPin and (cert == "" or cert == localPin:upper()) then
                values.address, values.localIdentity, values.adapter = "127.0.0.1", true, nil
            end
            values.password = secret
            values.reconnect = UI.settings.reconnect
            password:SetText("")
            UI.sessionProgress, UI.sessionStage, UI.sessionError, UI.requiredMap = nil, nil, nil, nil
            UI.diagnosticEndpoint = {address = host, port = endpointPort}
            local completed
            completed = function(success, state)
                if not success then
                    local observed = state.presentedPin
                    if state.canReview and Storage.fingerprint(observed) and #observed == 64 then
                        local changed = state.expectedPin and state.expectedPin ~= ""
                        failure(state.error or "Review the server certificate.", "certificate")
                        local message = key .. "\n"
                        if changed then message = message .. "Expected: " .. state.expectedPin:gsub("(%x%x%x%x%x%x%x%x)", "%1 ") .. "\n" end
                        message = message .. "New: " .. observed:gsub("(%x%x%x%x%x%x%x%x)", "%1 ") .. "\nTrust this identity for future connections?"
                        C.dialog(changed and "Server certificate changed" or "Trust this LAN host?", message, function()
                                values.pin, values.retryOf = observed, state.id
                                local ok, reason = session.Start(action, values, completed)
                                if ok then UI.Show("ConnectionProgress") else failure(reason, "certificate") end
                            end, "warning", 270)
                        return
                    end
                    failure(state.error or "The connection request could not be completed.", state.stage or session.Stage())
                elseif action == "test" then
                    UI.sessionStage = "tested"
                    UI.sessionProgress = state.challenge.name .. " responded in " .. state.pingMs .. " ms."
                    UI.Log(UI.sessionProgress)
                    if UI.page == "ConnectionProgress" then UI.Show("ConnectionProgress") end
                else
                    local entry = Storage.server({
                        name = state.status.name, address = host, port = endpointPort, last_connected = os.time(),
                        listingId = values.listingId, origin = values.origin
                    })
                    if entry then
                        table.insert(UI.history, 1, entry)
                        if #UI.history > 100 then table.remove(UI.history) end
                        if not Storage.write("history", UI.history) then UI.Log("Could not save connection history.") end
                    end
                    UI.Log("Authorized session established with " .. state.status.name .. ".")

                    checkMap(state)
                end
            end
            local ok, reason = session.Start(action, values, completed)
            if ok then UI.Show("ConnectionProgress") else
                UI.sessionError = reason
                UI.Show("ConnectionError")
            end
        end

        local buttons = C.actions(parent, {
            {"Connect", function() go("begin") end, 120, true},
            {"Disconnect", function() UI.Disconnect() end},
            {"Test Connection", function() go("test") end, 130}
        })
        local nextUpdate = 0
        connectionStatus.Think = function(self)
            if SysTime() < nextUpdate then return end
            nextUpdate = SysTime() + 1
            self:SetText(session.BridgeStatus())
            buttons[1]:SetEnabled(not session.Busy() and not session.Connected())
            buttons[2]:SetEnabled(session.Busy() or session.Connected())
            buttons[3]:SetEnabled(not session.Busy() and not session.Connected())
        end
    end

    function UI.Disconnect()
        timer.Remove("GLink.MapChangeStart")
        timer.Remove("GLink.MapChangeTimeout")
        syncPending, UI.sessionStage = nil, nil
        UI.world.Exit()
        if not session.Disconnect(function(success, state)
            if success then
                UI.Log("Disconnected from the GLink session.")
                UI.Show("Direct IP")
            else
                UI.sessionError = state.error or "Could not close the connection."
                UI.Show("ConnectionError")
            end
        end) then
            UI.sessionError = "Could not send the disconnect request."
            UI.Show("ConnectionError")
        end
    end

    pages.ConnectionProgress = function(parent)
        C.heading(parent, "Connection progress")
        local status = C.label(parent, "")
        local progress = C.progress(parent)
        progress.Think = function(self)
            local stage = UI.sessionStage or session.Stage()
            status:SetText(UI.sessionProgress or labels[stage] or "Waiting for GLink…")
            self:SetFraction(fractions[stage] or 0)
        end
        C.actions(parent, {
            {UI.sessionStage == "tested" and "Direct Connect" or "Cancel",
                UI.sessionStage == "tested" and open("Direct IP") or UI.Disconnect, 140},
            {"Copy Diagnostic Report", copyDiagnostics, 162}
        })
    end

    pages.ConnectionError = function(parent)
        C.heading(parent, "Connection error")
        if UI.sessionStage then C.label(parent, labels[UI.sessionStage], "GL.Small") end
        C.label(parent, UI.sessionError or "The session could not be established.", nil, themes.error)
        C.actions(parent, {{"Direct Connect", open("Direct IP"), 140, true}, {"Copy Diagnostic Report", copyDiagnostics, 162}})
    end

    pages.History = function(parent)
        C.heading(parent, "Connection history", "Verified GLink sessions on this installation.")
        local list = C.list(parent, {"Server", "Address", "Connected"}, 225)
        for _, entry in ipairs(UI.history) do
            C.line(list, entry, entry.name, Storage.formatAddress(entry.address, entry.port),
                entry.last_connected and os.date("%Y-%m-%d %H:%M", entry.last_connected) or "—")
        end
        list.DoDoubleClick = function(_, _, line) direct(line.GLData) end
        C.actions(parent, {{"Saved Servers", open("Saved")}, {"Direct Connect", open("Direct IP")}})
    end

end

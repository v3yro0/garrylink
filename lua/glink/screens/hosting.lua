return function(UI, C, Storage)
    local Launcher = UI.session.Launcher
    local Maps = include("glink/maps.lua")
    local defaults = {name = "GLink server", description = "", port = 27020,
        maxPlayers = 8, map = "gm_flatgrass", visibility = "LAN"}
    local window

    local function state()
        local report = Storage.read("hosting/state")
        if type(report) ~= "table" or report.securityPolicy~=1 or type(report.lease) ~= "string" or
            type(report.time) ~= "number" or math.abs(os.time() - report.time) > 5 then return nil end
        return report
    end

    function UI.LocalHostPin(address, port)
        local report = state()
        if not report or report.phase ~= "Running" or report.port ~= port or
            type(report.fingerprint) ~= "string" then return nil end
        if address:lower() == "localhost" or address == "127.0.0.1" or address == "::1" or address == "[::1]" then return report.fingerprint end
        for _, candidate in ipairs(report.addresses or {}) do
            if candidate == address then return report.fingerprint end
        end
    end

    local function open()
        if IsValid(window) then window:MoveToFront(); return end
        local first = state()
        local cached = Storage.read("hosting/configuration")
        local configuration = first and first.config or type(cached) == "table" and cached or defaults
        window = C.window("Add Server", 700, 650, true)
        local footer = vgui.Create("DPanel", window)
        footer:SetPaintBackground(false)
        footer:SetTall(80)
        footer:Dock(BOTTOM)
        footer:SetZPos(1)
        local scroll = C.scroll(window)
        scroll:Dock(FILL)
        scroll:SetZPos(2)
        local parent = scroll:GetCanvas()
        local name = C.entry(parent, "Server name", configuration.name)
        local description = C.entry(parent, "Server description", configuration.description)
        local port = C.entry(parent, "Port", configuration.port, "numeric")
        local maximum = C.entry(parent, "Maximum players", configuration.maxPlayers, "numeric")
        local map = Maps.Valid(game.GetMap()) and game.GetMap() or configuration.map
        local visibility = configuration.visibility == "Internet" and "Internet" or "LAN"
        C.dropdown(parent, "Installed map", Maps.Choices(), map, function(value) map = value end)
        C.dropdown(parent, "Visibility", {"LAN", "Internet"}, visibility,
            function(value) visibility = value end)
        C.label(parent, "Internet reachability is unverified until independently confirmed.", "GL.Small")

        local dedicated = C.check(parent, "Dedicated hosting (do not join from this game)", false)
        local send
        C.label(parent, "Session password", "GL.Small")
        local password = C.actions(parent, {{"Set session password…", function()
            send("password")
        end, 175}})[1]
        local passwordStatus = C.label(parent, "", "GL.Small")

        local status = C.label(parent, "")
        local address = C.label(parent, "", "GL.Small")
        local fingerprint = C.entry(parent, "TLS SHA-256 fingerprint", "")
        fingerprint:SetEditable(false)
        local log = C.entry(parent, "Server console", "")
        log:SetMultiline(true)
        log:SetEditable(false)
        log:SetTall(114)
        local current, pending, requested, queued, operationError
        send = function(action, config, mapHash)
            local report = state()
            if queued then return end
            operationError = nil
            if not report then
                queued = true
                Launcher.Ensure("hosting", state, function(ready, problem)
                    if not IsValid(status) then return end
                    queued = nil
                    if ready then send(action, config, mapHash)
                    else operationError = problem end
                end)
                return
            end
            if pending or report.busy then return end
            local id = util.SHA256(report.lease .. "|hosting|" .. SysTime() .. "|" .. math.random())
            if not Storage.write("hosting/request", {lease = report.lease, id = id, action = action,
                configuration = config, mapSha256=mapHash}) then
                operationError = "Could not contact Hosting Manager."
                return
            end
            pending, requested = id, SysTime()
            if (action == "start" or action == "restart") and not dedicated:GetChecked() then
                local deadline = SysTime() + 85
                timer.Create("GLink.HostJoin", .25, 0, function()
                    local nextState = state()
                    if SysTime() > deadline then timer.Remove("GLink.HostJoin"); return end
                    if not nextState or nextState.lastRequest ~= id or nextState.busy then return end
                    timer.Remove("GLink.HostJoin")
                    if nextState.phase == "Running" and not nextState.error then
                        if IsValid(window) then window:Close() end
                        UI.JoinHosted(nextState)
                    end
                end)
            end
        end

        local function start(action)
            local title, info = string.Trim(name:GetValue()), string.Trim(description:GetValue())
            local servicePort, players = tonumber(port:GetValue()), tonumber(maximum:GetValue())
            if title == "" or #title > 80 or #info > 240 or title:find("%c") or info:find("%c") or
                not servicePort or servicePort % 1 ~= 0 or servicePort < 1 or servicePort > 65535 or
                not players or players % 1 ~= 0 or players < 1 or players > 32 then
                C.dialog("Invalid server", "Enter a server name, a port from 1 to 65535, and 1 to 32 players.", nil, "error")
                return
            end
            if not Maps.Installed(map) then
                C.dialog("Map unavailable", map .. " must be mounted before hosting.", nil, "error")
                return
            end
            local config={name=title, description=info, port=servicePort, maxPlayers=players, map=map, visibility=visibility}
            local bsp="maps/"..map..".bsp"
            if file.Size(bsp,"GAME")>256*1024*1024 then operationError="Map exceeds the 256 MiB verification limit."; return end
            if queued or pending then return end
            queued=true
            local code=file.AsyncRead(bsp,"GAME",function(_,_,result,bytes)
                queued=false
                if not IsValid(window) then return end
                if result~=FSASYNC_OK or not bytes or bytes:sub(1,4)~="VBSP" then operationError="Could not read the selected BSP."; return end
                send(action,config,util.SHA256(bytes))
            end)
            if code~=FSASYNC_OK then queued=false; operationError="Could not queue map verification." end
        end

        local function copyAddress()
            if not current or current.phase ~= "Running" or not current.port or not current.addresses or
                not current.addresses[1] then return end
            SetClipboardText(Storage.formatAddress(current.addresses[1], current.port))
            UI.Log("Connection address copied.")
        end

        local actions = C.actions(footer, {
            {"Start Server", function() start("start") end, 105, true},
            {"Stop Server", function() send("stop") end, 100},
            {"Restart Server", function() start("restart") end, 115},
            {"Cancel", function() window:Close() end, 80}
        })
        local copy = C.actions(footer, {
            {"Copy Connection Address", copyAddress, 172},
            {"Copy TLS Fingerprint", function()
                if current and current.phase == "Running" and current.fingerprint then
                    SetClipboardText(current.fingerprint)
                    UI.Log("TLS fingerprint copied.")
                end
            end, 145}
        })

        footer.Think=function(self)
            local height=actions[1]:GetParent():GetTall()+copy[1]:GetParent():GetTall()+10
            if self:GetTall()~=height then self:SetTall(height) end
        end
        local nextRead = 0
        local function refresh()
            local now = SysTime()
            if now < nextRead then return end
            nextRead = now + .25
            current = state()
            local running = current and current.phase == "Running" and current.port ~= nil
            if current and current.lastRequest == pending and not current.busy then pending = nil end
            if pending and ((not current and now - requested > 6) or
                (current and not current.busy and now - requested > 25)) then
                pending = nil
                operationError = "Hosting Manager did not complete the request."
            end
            local ready = not queued and not pending and (not current or not current.busy)
            password:SetEnabled(ready)
            actions[1]:SetEnabled(ready and not running)
            actions[2]:SetEnabled(ready and running == true)
            actions[3]:SetEnabled(ready and running == true)
            copy[1]:SetEnabled(running == true)
            copy[2]:SetEnabled(running == true)
            passwordStatus:SetText(current and current.passwordSet and "Saved in Windows. Use Show password in Hosting Manager." or
                "A private password is generated on first start if you leave it unset.")
            if current then
                local line = current.phase or "Stopped"
                if running then
                    line = line .. " | Players " .. (current.players or "—") .. "/" .. (current.config.maxPlayers or "—")
                end
                status:SetText(line .. "\n" .. (operationError or current.error or current.reachability or current.detail or current.notice or "") ..
                    (running and current.networkDiagnostics and ("\n"..current.networkDiagnostics) or ""))
            else
                status:SetText(operationError or (queued and Launcher.Status("hosting")) or "Hosting Manager starts on demand.")
            end
            local nextAddress = running and table.concat(current.addresses or {}, ", ") .. "  |  Port " .. current.port or ""
            local nextPin = running and current.fingerprint or ""
            local nextLog = current and current.log or ""
            address:SetText(nextAddress)
            if fingerprint:GetValue() ~= nextPin then fingerprint:SetText(nextPin) end
            if log:GetValue() ~= nextLog then log:SetText(nextLog) end
        end
        status.Think = refresh
        refresh()
    end

    UI.OpenHost = open
end

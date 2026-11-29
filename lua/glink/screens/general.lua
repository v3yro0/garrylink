return function(UI, C, Storage, open)
    local pages = UI.pages

    local function brand(parent, title)
        local panel = C.row(parent, 82)
        local logo = C.logo(panel, 74, function()
            UI.logoClicks = (UI.logoClicks or 0) + 1
            if UI.logoClicks >= 7 then
                UI.developer = true
                UI.Show("Developer")
            end
        end)
        logo:Dock(LEFT)
        logo:DockMargin(0, 0, 10, 0)
        local copy = vgui.Create("DPanel", panel)
        copy:SetPaintBackground(false)
        copy:Dock(FILL)
        C.heading(copy, title, "“" .. UI.motto .. "”")
        C.label(copy, "GLink " .. UI.version, "GL.Small")
    end

    pages.Home = function(parent)
        brand(parent, "Welcome to GLink")
        local bridge = C.label(parent, "", "GL.Small")
        bridge.Think = function(self)
            local now = SysTime()
            if self.GLNextUpdate and now < self.GLNextUpdate then return end
            self.GLNextUpdate = now + .5
            self:SetText(UI.session.BridgeStatus())
        end
        C.actions(parent, {{"Internet Servers", open("Internet"), 170, true}, {"Saved Servers", open("Saved"), 170}})
        C.actions(parent, {{"Direct Connect", open("Direct IP"), 170}, {"Diagnostics", open("Diagnostics"), 170}})
        C.actions(parent, {{"Settings", open("Settings"), 170}, {"About GLink", open("About"), 170}})
        C.actions(parent, {{"Add Server", UI.OpenHost, 115}})
    end

    pages.Settings = function(parent)
        C.heading(parent, "Settings")
        local draft = table.Copy(UI.settings)
        if UI.settingsUnreadable then
            C.label(parent, "Settings could not be read. Preserve or move the existing settings file before saving.", nil, C.theme.error)
        end
        C.dropdown(parent, "Theme", Storage.themes, draft.theme, function(value)
            draft.theme = value
            C.theme.apply(draft)
        end)
        C.slider(parent, "Glass opacity", 25, 100, draft.opacity, function(value)
            draft.opacity = value
            C.theme.apply(draft)
        end)
        local body = UI.body
        body.OnRemove = function() C.theme.apply(UI.settings) end
        C.dropdown(parent, "Spectator camera key", Storage.keys, draft.key, function(value) draft.key = value end)
        C.dropdown(parent, "Network inspector key", Storage.keys, draft.inspector, function(value) draft.inspector = value end)
        C.label(parent, "Automatic reconnection retries an interrupted session. Other session preferences apply as their features become available.", "GL.Small")
        local choices = {
            {"reconnect", "Automatic reconnection"}, {"interpolation", "Movement interpolation"},
            {"debug", "Network debugging"}, {"clientAddons", "Allow approved client-side addons"},
            {"approve", "Request download approval"}, {"restore", "Restore local addons after disconnecting"},
            {"sound", "Connection sounds"}
        }
        for _, choice in ipairs(choices) do
            local key = choice[1]
            C.check(parent, choice[2], draft[key], function(value) draft[key] = value end)
        end
        local function persist(value)
            if UI.settingsUnreadable or not Storage.write("settings", value) then
                C.dialog("Settings error", "GLink could not save the settings file.", nil, "error")
                return
            end
            UI.settings = value
            C.theme.apply(value)
            UI.Log("Settings saved.")
            UI.Show("Settings")
        end
        C.actions(parent, {
            {"Apply settings", function()
                if draft.key == draft.inspector then
                    C.dialog("Settings error", "Choose a different key for each tool.", nil, "error")
                    return
                end
                persist(draft)
            end, 130, true},
            {"Restore defaults", function()
                C.dialog("Restore defaults", "Replace the saved GLink settings with the defaults?", function()
                    persist(table.Copy(Storage.defaults))
                end, "warning")
            end, 140}
        })
    end

    pages.About = function(parent)
        brand(parent, "About GLink")
        C.label(parent, "Build: Windows Foundation Alpha | MIT")
        C.label(parent, "Concept and project direction: GLink Developer\nDevelopment assistance: ChatGPT / Codex")
        C.label(parent, "GLink is an independent community project unaffiliated with Facepunch or Valve.")
        C.label(parent, "Discovered secrets: " .. (UI.developer and "1" or "0"))
        C.label(parent, "Install a newer portable GLink package to update.")
    end

    pages.Developer = function(parent)
        C.heading(parent, "Developer information")
        C.label(parent, "Build: Windows Foundation Alpha\nProtocol: HTTPS v1 via GLink Bridge")
        local developer = GetConVar("glink_developer"):GetBool()
        C.actions(parent, {{"Component lab", developer and open("Lab") or nil, 135}, {"Activity log", open("Logs")}})
    end

    pages.Logs = function(parent)
        C.heading(parent, "Activity log")
        local log = vgui.Create("DTextEntry", parent)
        log:Dock(TOP)
        log:SetTall(260)
        log:SetMultiline(true)
        log:SetEditable(false)
        log:SetFont("GL.Text")
        log:SetText(table.concat(UI.logs, "\n"))
        C.actions(parent, {
            {"Copy log", function() SetClipboardText(log:GetValue()) end},
            {"Clear log", function() UI.logs = {}; UI.Show("Logs") end},
            {"Diagnostics", open("Diagnostics")}
        })
    end

    pages.Players = function(parent)
        C.heading(parent, "Connected players")
        local status = C.label(parent, "")
        local list = C.list(parent, {"Player", "Individual ping", "Session playtime"}, 225)
        local rendered
        local nextUpdate = 0
        status.Think = function(self)
            if SysTime() < nextUpdate then return end
            nextUpdate = SysTime() + 1
            local state = UI.session.State()
            if state == rendered then return end
            rendered = state
            list:Clear()
            if not UI.session.Connected() or not state or not state.status then
                self:SetText("No active GLink session.")
                return
            end
            local roster = state.status
            self:SetText(string.format("%s | %d/%d players | %s\nMap: %s | Required addons: —",
                roster.name, #roster.players, roster.maxPlayers, state.reconnecting and "Reconnecting…" or
                (state.pingMs and state.pingMs .. " ms round trip" or "Connected"),
                roster.worldMap or roster.map and roster.map.name or "Unspecified"))
            for _, player in ipairs(roster.players) do
                local seconds = player.playtimeSeconds
                C.line(list, player, player.nickname, player.pingMs and player.pingMs .. " ms" or "—",
                    string.format("%02d:%02d:%02d", math.floor(seconds / 3600),
                        math.floor(seconds % 3600 / 60), seconds % 60))
            end
        end
        if not UI.session.Connected() then status:SetText("No active GLink session.") end
        local state = UI.session.State()
        if UI.session.Connected() and state and state.status and state.status.worldMap then
            C.actions(parent, {{UI.world.Active() and "Leave shared world" or "Enter shared world", function()
                if UI.world.Active() then UI.world.Exit(); UI.Show("Players"); return end
                if UI.camera.Active() then UI.camera.Toggle() end
                local ok, problem = UI.world.Enter()
                if ok then UI.window:SetVisible(false)
                else C.dialog("Shared world unavailable", problem, nil, "error") end
            end, 150, true}})
        end
        C.actions(parent, {{"Session chat", UI.session.Connected() and open("Chat") or nil},
            {"Spectator camera", open("Camera"), 145}, {"Network inspector", open("Inspector"), 145},
            {"Disconnect", UI.session.Connected() and UI.Disconnect or nil}, {"Direct Connect", open("Direct IP")}})
    end
    pages.Chat = function(parent)
        C.heading(parent, "Session chat")
        local transcript = C.entry(parent, "Recent messages", "")
        transcript:SetMultiline(true)
        transcript:SetEditable(false)
        transcript:SetTall(160)
        local message = C.entry(parent, "Message", "")
        message:SetMaximumCharCount(180)
        local sent = C.label(parent, "")
        local function submit()
            local value = string.Trim(message:GetValue())
            if value == "" or #value > 180 or value:find("%c") then
                sent:SetText("Enter up to 180 bytes of text.")
                return
            end
            local ready = UI.session.SendChat(value, function(ok, state)
                if not IsValid(sent) then return end
                sent:SetText(ok and "Message sent." or state.error)
                if ok and message:GetValue() == value then message:SetText("") end
            end)
            sent:SetText(ready and "Sending message…" or "Wait for an active session before sending.")
        end
        message.OnEnter = submit
        local buttons = C.actions(parent, {{"Send", submit, 100, true}, {"Return to players", open("Players"), 150}})
        local previous = ""
        local nextUpdate = 0
        transcript.Think = function(self)
            if SysTime() < nextUpdate then return end
            nextUpdate = SysTime() + .5
            local state = UI.session.State()
            local active = UI.session.Connected() and state and state.status
            buttons[1]:SetEnabled(active and not state.reconnecting and not UI.session.Busy() or false)
            local lines = {}
            for _, chat in ipairs(active and state.status.chat or {}) do
                lines[#lines + 1] = chat.nickname .. ": " .. chat.text
            end
            local text = table.concat(lines, "\n")
            if text ~= previous then self:SetText(text); previous = text end
        end
    end
    pages.Camera = function(parent)
        C.heading(parent, "Spectator camera", "Local single-player debugging camera.")
        C.label(parent, UI.settings.key .. " toggles the camera. Use WASD to move, the mouse to look, Space and Ctrl to change elevation, Shift to move faster, and the wheel to change speed.")
        C.label(parent, "Remote player representations require world synchronization.", "GL.Small")
        C.actions(parent, {
            {UI.camera.Active() and "Stop camera" or "Start camera", UI.camera.Available() and not UI.world.Active() and function()
                if UI.camera.Toggle() then UI.window:SetVisible(false) else UI.Show("Camera") end
            end or nil, 125, true},
            {"Return to players", open("Players"), 150}
        })
    end
    pages.Inspector = function(parent)
        C.heading(parent, "Network inspector")
        local latency = C.label(parent, "Round trip: —")
        local graph = C.panel(parent, 115)
        local points, nextUpdate = {}, 0
        latency.Think = function(self)
            if SysTime() < nextUpdate then return end
            nextUpdate = SysTime() + 2
            local state = UI.session.State()
            if UI.session.Connected() and state and state.pingMs then
                self:SetText("HTTPS round trip: " .. state.pingMs .. " ms")
                points[#points + 1] = state.pingMs
                if #points > 50 then table.remove(points, 1) end
            else
                self:SetText("Round trip: —")
            end
        end
        graph.PaintOver = function(_, w, h)
            local peak = 10
            for _, value in ipairs(points) do peak = math.max(peak, value) end
            surface.SetDrawColor(C.theme.focus)
            for i = 2, #points do
                surface.DrawLine(6 + (i - 2) * (w - 12) / 49, h - 6 - points[i - 1] * (h - 12) / peak,
                    6 + (i - 1) * (w - 12) / 49, h - 6 - points[i] * (h - 12) / peak)
            end
        end
        for _, metric in ipairs({"Packet loss", "Network update rate", "Replicated entities",
            "Physics objects", "Incoming bandwidth", "Outgoing bandwidth", "Synchronization error"}) do
            C.label(parent, metric .. "  —")
        end
        C.actions(parent, {{"Return to players", open("Players"), 150}})
    end
end

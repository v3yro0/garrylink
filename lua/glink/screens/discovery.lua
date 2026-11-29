return function(UI, C, Storage)
    local Discovery = include("glink/discovery.lua")
    local directory = Storage.read("directory")
    if type(directory) ~= "table" then directory = {} end
    if type(directory.url) ~= "string" then directory.url = "" end
    if type(directory.pin) ~= "string" then directory.pin = "" end
    local results, resolvedOrigin = {}, directory.url

    local function saved(entry, internet)
        local server = entry.server
        if UI.savedUnreadable or #UI.saved >= Storage.maxServers then
            C.dialog("Could not save server", "The saved server list is full or unavailable.", nil, "error")
            return
        end
        for _, known in ipairs(UI.saved) do
            if known.address:lower() == server.host:lower() and known.port == server.port then
                C.dialog("Saved Servers", "This endpoint is already saved.")
                return
            end
        end
        local entry = Storage.server({name = server.name, address = server.host, port = server.port,
            description = server.description, origin = internet and resolvedOrigin or nil, listingId = internet and entry.id or nil})
        if not entry then return end
        local list = table.Copy(UI.saved)
        table.insert(list, entry)
        if not Storage.write("servers", list) then
            C.dialog("Could not save server", "GLink could not write the saved server list.", nil, "error")
            return
        end
        UI.saved, UI.savedSelection = list, entry.id
        UI.Log("Saved " .. entry.name .. ".")
    end

    function UI.OpenSavedListing(server)
        if directory.url ~= "" and directory.url ~= server.origin then
            C.dialog("Directory changed", "Select this server in its original Internet directory.", nil, "warning")
            return
        end
        local ok, problem = Discovery.Request(UI.session, "internet", {directory=directory.url, pin=directory.pin}, function(response)
            for _, item in ipairs(response.listings or {}) do
                if (response.origin or directory.url) == server.origin and item.id == server.listingId then
                    UI.direct = {address=item.server.host, port=item.server.port, origin=server.origin, listingId=item.id}
                    UI.Show("Direct IP")
                    return
                end
            end
            C.dialog("Public server unavailable", response.error or "The saved server is no longer listed.", nil, "error")
        end)
        if not ok then C.dialog("Directory unavailable", problem, nil, "error") end
    end

    local function showBrowser(parent, internet)
        local mode = internet and "internet" or "lan"
        C.heading(parent, internet and "Internet Servers" or "LAN Servers")
        C.actions(parent, {{"Add Server", UI.OpenHost, 106}})
        if not internet then
            local bridge = Storage.read("bridge/state") or {}
            local adapters = {"Automatic"}
            for _, address in ipairs(bridge.interfaces or {}) do adapters[#adapters+1] = address end
            C.dropdown(parent, "Local network adapter", adapters, UI.lanAdapter or "Automatic", function(value)
                UI.lanAdapter = value ~= "Automatic" and value or nil
            end)
        end
        local url, pin
        if internet then
            url = C.entry(parent, "Directory HTTPS address (blank for automatic)", directory.url)
            pin = C.entry(parent, "Directory certificate SHA-256 (optional)", directory.pin)
        end
        local search = C.entry(parent, "Search servers, addresses, or maps", "")
        local hideEmpty = C.check(parent, "Hide empty servers", false)
        local hideFull = C.check(parent, "Hide full servers", false)
        local list = C.list(parent, {"Server", "Map", "Players", "Ping", "Password", "Protocol", "Status"}, 214)
        local details = C.label(parent, "Select a server.")
        local status = C.label(parent, "", "GL.Small")
        local selected, buttons, reportButton
        local function select(entry)
            selected = entry
            local row = entry and entry.server
            buttons[2]:SetEnabled(row ~= nil and row.protocol == 1)
            buttons[3]:SetEnabled(row ~= nil)
            if reportButton then
                reportButton:SetEnabled(entry ~= nil and type(entry.id) == "string")
            end
            if row then
                details:SetText(row.name .. "\n" .. Storage.formatAddress(row.host, row.port) ..
                    (row.description ~= "" and ("\n" .. row.description) or ""))
            else
                details:SetText("Select a server.")
            end
        end

        local function render()
            list:Clear()
            select(nil)
            local query = string.Trim(search:GetValue()):lower()
            for _, entry in ipairs(results[mode] or {}) do
                local row = entry.server
                if (not hideEmpty:GetChecked() or row.players > 0) and
                    (not hideFull:GetChecked() or row.players < row.maxPlayers) and
                    (row.name .. " " .. row.host .. " " .. (row.map or "") .. " " .. row.description):lower():find(query, 1, true) then
                    C.line(list, entry, row.name, row.map or "—", row.players .. "/" .. row.maxPlayers,
                        entry.pingMs and entry.pingMs .. " ms" or "—", row.password and "Required" or "Open",
                        row.protocol == 1 and "Compatible" or ("Version " .. row.protocol),
                        internet and "Listed" or "Responded")
                end
            end
        end

        local function connect(entry)
            if not entry or entry.server.protocol ~= 1 then return end
            UI.direct = {address = entry.server.host, port = entry.server.port, endpoints = entry.endpoints,
                origin = internet and resolvedOrigin or nil, listingId = internet and entry.id or nil, adapter = not internet and UI.lanAdapter or nil}
            UI.Show("Direct IP")
        end

        local function refresh()
            local options = {adapter = not internet and UI.lanAdapter or nil}
            if internet then
                local address = string.Trim(url:GetValue())
                local fingerprint = Storage.fingerprint(pin:GetValue())
                if #address > 512 or (address ~= "" and not address:match("^https://")) or address:find("[%c%s]") or
                    not fingerprint then
                    status:SetText("Enter a valid HTTPS directory origin and optional certificate fingerprint.")
                    return
                end
                options.directory, options.pin = address, fingerprint
            end
            local ok, problem = Discovery.Request(UI.session, mode, options, function(response)
                if not response.error then
                    results[mode] = response.listings or {}
                    if not internet then
                        timer.Create("GLink.LanExpiry", 30, 1, function()
                            results.lan = {}
                            if UI.page == "LAN" and IsValid(UI.window) then UI.Show("LAN") end
                        end)
                    end
                    if internet then
                        resolvedOrigin = response.origin or options.directory
                        directory = {url = options.directory, pin = options.pin}
                        Storage.write("directory", directory)
                    end
                end
                if not IsValid(status) then return end
                buttons[1]:SetEnabled(true)
                if response.error then
                    status:SetText(response.error)
                else
                    local count = #results[mode]
                    status:SetText(count == 0 and (internet and "The directory has no live listings." or
                        "No compatible servers replied on this LAN.") or (count .. " servers found."))
                    render()
                end
            end)
            if ok then
                buttons[1]:SetEnabled(false)
                status:SetText(internet and "Refreshing public directory…" or "Scanning the local network…")
            else
                status:SetText(problem)
            end
        end

        buttons = C.actions(parent, {
            {"Refresh", refresh, 92, true},
            {"Direct Connect", function() connect(selected) end, 128},
            {"Save server", function() if selected then saved(selected, internet) end end, 102}
        })
        if internet then
            reportButton = C.actions(parent, {{"Report listing", function()
                if not selected or not selected.id then return end
                local entry = selected
                local window = C.window("Report listing", 470, 210, true)
                local reason = C.entry(window, "Why should the directory operator review this listing?", "")
                reason:SetMaximumCharCount(240)
                local feedback = C.label(window, "")
                C.actions(window, {{"Send report", function()
                    local text = string.Trim(reason:GetValue())
                    if text == "" or #text > 240 or text:find("%c") then
                        feedback:SetText("Enter a short report reason.")
                        return
                    end
                    local ok, problem = Discovery.Request(UI.session, "report", {directory = directory.url,
                        pin = directory.pin, listingId = entry.id, reason = text}, function(response)
                        if not IsValid(feedback) then return end
                        feedback:SetText(response.error or "Report received by the directory.")
                    end)
                    feedback:SetText(ok and "Sending report…" or problem)
                end, 110, true}, {"Close", function() window:Close() end}})
            end, 115}})[1]
        end

        list.OnRowSelected = function(_, _, line) select(line.GLData) end
        list.DoDoubleClick = function(_, _, line) connect(line.GLData) end
        search.OnChange, hideEmpty.OnChange, hideFull.OnChange = render, render, render
        render()
    end

    UI.pages.Internet = function(parent) showBrowser(parent, true) end
    UI.pages.LAN = function(parent) showBrowser(parent, false) end
end

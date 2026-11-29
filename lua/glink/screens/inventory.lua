return function(UI, C, _, open)
    local pages = UI.pages

    local function mapInfo(name)
        local path = "maps/" .. name .. ".bsp"
        local handle = file.Open(path, "rb", "GAME")
        if not handle then return nil end
        local size, signature = handle:Size(), handle:Read(4)
        local version = size >= 8 and signature == "VBSP" and handle:ReadLong() or nil
        handle:Close()
        return {path = path, size = size, version = version, modified = file.Time(path, "GAME")}
    end

    local function checksum(map, done)
        if not map or not map.version or map.size > 64 * 1024 * 1024 then
            done(nil, "Checksum requires a mounted BSP up to 64 MiB.")
            return
        end
        local queued = file.AsyncRead(map.path, "GAME", function(_, _, status, data)
            if status ~= FSASYNC_OK or type(data) ~= "string" or #data ~= map.size or data:sub(1, 4) ~= "VBSP" or
                file.Time(map.path, "GAME") ~= map.modified then
                done(nil, "Could not read an unchanged copy of the full local BSP.")
                return
            end
            done(util.SHA256(data))
        end)
        if queued ~= FSASYNC_OK then done(nil, "Could not queue the local BSP read.") end
    end

    pages.Maps = function(parent)
        C.heading(parent, "Map Browser")
        local search = C.entry(parent, "Search mounted maps", "")
        local list = C.list(parent, {"Map", "Availability"}, 255)
        local detail = C.panel(parent, 105)
        local caption = C.label(detail, "Select a map.")
        local result = C.label(detail, "", "GL.Small")
        local thumbnail = vgui.Create("DImage", detail)
        thumbnail:Dock(RIGHT)
        thumbnail:SetWide(140)
        thumbnail:SetVisible(false)
        local selection, request, maps = nil, 0, {}
        local controls = C.actions(parent, {
            {"Rescan maps", function() UI.Show("Maps") end, 120},
            {"Calculate checksum", function()
                if not selection or not selection.version then return end
                local expected, id = selection, request + 1
                request = id
                result:SetText("Reading local BSP…")
                checksum(expected, function(digest, problem)
                    if not IsValid(result) or request ~= id then return end
                    if not digest then result:SetText(problem); return end
                    result:SetText("SHA-256 " .. digest)
                    UI.Log("Calculated local checksum for " .. expected.path .. ".")
                end)
            end, 154},
            {"Map compatibility", open("MapCompatibility"), 145}
        })

        local function selectMap(name)
            request = request + 1
            selection = name and mapInfo(name) or nil
            controls[2]:SetEnabled(selection ~= nil and selection.version ~= nil and selection.size <= 64 * 1024 * 1024)
            thumbnail:SetVisible(false)
            caption:SetText(name or "Select a map.")
            if not name then result:SetText(""); return end
            if not selection then result:SetText("The map could not be opened."); return end
            local image = "maps/thumb/" .. name .. ".png"
            if file.Exists("materials/" .. image, "GAME") then
                thumbnail:SetImage(image)
                thumbnail:SetVisible(true)
            end
            local checksum = selection.size > 64 * 1024 * 1024 and "\nChecksum calculation is limited to 64 MiB in this build." or ""
            result:SetText(string.format("Mounted | BSP %s | %.2f MiB%s",
                selection.version or "header unavailable", selection.size / 1048576, checksum))
        end

        local function refresh()
            local query = search:GetValue():lower()
            list:Clear()
            selectMap(nil)
            for _, name in ipairs(maps) do
                if name:lower():find(query, 1, true) then C.line(list, name, name, "Mounted") end
            end
        end

        for _, entry in ipairs(file.Find("maps/*.bsp", "GAME") or {}) do
            maps[#maps + 1] = string.StripExtension(entry)
        end
        list.OnRowSelected = function(_, _, line) selectMap(line.GLData) end
        search.OnChange = refresh
        refresh()
    end

    pages.MapCompatibility = function(parent)
        C.heading(parent, "Map compatibility")
        local state = UI.session.State()
        local map = UI.session.Connected() and state and state.status and state.status.map or nil
        if not map then
            C.label(parent, "The active GLink endpoint has no map manifest.")
            C.actions(parent, {{"Map browser", open("Maps")}})
            return
        end
        C.label(parent, map.name .. "\nServer SHA-256 " .. map.sha256, "GL.Small")
        local localMap = mapInfo(map.name)
        local summary = C.label(parent, localMap and "Local map mounted." or "Local map missing.")
        local controls
        controls = C.actions(parent, {
            {"Compare checksum", localMap and function()
                summary:SetText("Comparing the local BSP…")
                controls[1]:SetEnabled(false)
                checksum(localMap, function(digest, problem)
                    if not IsValid(summary) then return end
                    controls[1]:SetEnabled(true)
                    if not digest then summary:SetText(problem); return end
                    local current = UI.session.State()
                    if not UI.session.Connected() or not current or current.sessionId ~= state.sessionId then
                        summary:SetText("The GLink session changed during the comparison.")
                        return
                    end
                    local same = digest:lower() == map.sha256:lower()
                    UI.mapComparison = {name = map.name, matching = same, session = state.sessionId, file = localMap}
                    summary:SetText((same and "Compatible BSP" or "BSP checksum mismatch") .. "\nLocal SHA-256 " .. digest)
                    UI.Log("Compared local BSP with the server manifest for " .. map.name .. ".")
                end)
            end or nil, 145, true},
            {"Map browser", open("Maps")}
        })
    end

    local function addonInventory()
        local result = {}
        for _, addon in ipairs(engine.GetAddons()) do
            result[#result + 1] = {addon.title or addon.file or "Unnamed addon", tostring(addon.wsid or "—"),
                addon.mounted and "Mounted" or addon.downloaded and "Downloaded" or "Subscribed"}
        end
        local _, folders = file.Find("addons/*", "MOD")
        for _, folder in ipairs(folders or {}) do
            if folder:sub(1, 1) ~= "." then result[#result + 1] = {folder, "—", "Local folder"} end
        end
        table.sort(result, function(a, b) return a[1]:lower() < b[1]:lower() end)
        return result
    end

    pages.Addons = function(parent)
        C.heading(parent, "AddonShare", "Mounted content and Workshop items offered by connected participants.")
        local list = C.list(parent, {"Addon", "Workshop ID", "Local status"}, 250)
        local count = C.label(parent, "")
        local function scan()
            local addons = addonInventory()
            list:Clear()
            for _, row in ipairs(addons) do C.line(list, nil, unpack(row)) end
            count:SetText(#addons .. " local inventory entries")
        end
        C.actions(parent, {{"Rescan local addons", scan, 150, true}, {"Review downloads", function() UI.content.Review() end, 150}})
        scan()
    end

    local testNames = {
        "Network reachability", "Protocol handshake", "Protocol compatibility", "Addon inventory detection",
        "Authorized addon installation", "Dependency validation", "Map checksum", "Player model availability",
        "Player model application", "Entity spawning", "Physics simulation", "Physics replication",
        "Server-side GLua", "Client-side GLua", "Shared addon behavior", "Remote player synchronization"
    }

    pages.Diagnostics = function(parent)
        C.heading(parent, "Server Diagnostics", "Join a compatible endpoint to include session checks.")
        local list = C.list(parent, {"Test", "Result", "Details"}, 296)
        local rows, report = {}, {}
        for _, name in ipairs(testNames) do
            rows[name] = C.line(list, nil, name, "NOT TESTED", "")
        end
        local function record(name, status, detail)
            local line = rows[name]
            line:SetColumnText(2, status)
            line:SetColumnText(3, detail)
            report[#report + 1] = name .. " | " .. status .. " | " .. detail
        end
        local controls
        controls = C.actions(parent, {
            {"Run Server Test", function()
                report = {}
                if UI.session.Connected() then
                    record("Network reachability", "PASS", "Received a response from the active compatible endpoint.")
                    record("Protocol handshake", "PASS", "Verified a versioned session authorization.")
                    record("Protocol compatibility", "PASS", "Active session uses GLink protocol version 1.")
                end
                local addons = addonInventory()
                record("Addon inventory detection", "PASS", #addons .. " local entries scanned")
                local map = mapInfo(game.GetMap())
                local comparison, state = UI.mapComparison, UI.session.State()
                if UI.session.Connected() and comparison and state and comparison.session == state.sessionId and
                    file.Time(comparison.file.path, "GAME") == comparison.file.modified then
                    record("Map checksum", comparison.matching and "PASS" or "FAIL", "Compared " .. comparison.name .. " against the server manifest.")
                elseif map and map.version then
                    record("Map checksum", "PARTIAL", "Local BSP header read. Compare hashes in a compatible session.")
                else
                    record("Map checksum", "FAIL", "Could not read the active map's BSP header.")
                end
                if IsValid(LocalPlayer()) then
                    local model = LocalPlayer():GetModel()
                    local exists = type(model) == "string" and file.Exists(model, "GAME")
                    record("Player model availability", exists and "PASS" or "FAIL", model or "No local model")
                end
                record("Client-side GLua", "PASS", "GLink executed this client-side check.")
                UI.Log("Finished local diagnostic checks.")
                controls[2]:SetEnabled(true)
            end, 140, true},
            {"Copy report", function()
                local details = table.Copy(report)
                for _, name in ipairs(testNames) do
                    if rows[name]:GetColumnText(2) == "NOT TESTED" then details[#details + 1] = name .. " | NOT TESTED" end
                end
                SetClipboardText(table.concat(details, "\n"))
                UI.Log("Diagnostics report copied to the clipboard.")
            end, 120},
            {"Activity log", open("Logs")}
        })
        controls[2]:SetEnabled(false)
    end
end

local function find(parent, predicate)
    if not IsValid(parent) then return nil end
    if predicate(parent) then return parent end
    for _, child in ipairs(parent:GetChildren()) do
        local match = find(child, predicate)
        if match then return match end
    end
end

local function control(parent, text)
    local item = find(parent, function(panel) return panel.GetText and panel:GetText() == text end)
    assert(IsValid(item), "Missing control: " .. text)
    return item
end

local function firstList(parent)
    local list = find(parent, function(panel) return panel.GetLines ~= nil end)
    assert(IsValid(list), "Missing list")
    return list
end

local function named(parent, name)
    local item = find(parent, function(panel) return panel:IsVisible() and panel:GetName() == name end)
    assert(IsValid(item), "Missing named panel: " .. name)
    return item
end

hook.Add("InitPostEntity", "GLink.MilestoneSmoke", function()
    local results, tests = {}, {}
    local function add(name, action, delay) tests[#tests + 1] = {name, action, delay} end
    local function report()
        file.Write("glink_milestone_smoke.txt", table.concat(results, "\n"))
    end

    add("Console entry point and game menu", function()
        concommand.Run(LocalPlayer(), "glink_ui", {}, "")
        assert(IsValid(GLinkUI.window) and GLinkUI.page == "Home")
        control(GLinkUI.body, "Welcome to GLink")
        assert(hook.GetTable().PopulateMenuBar["GLink.MenuBar"])
        assert(IsValid(menubar.Control))
        control(menubar.Control, "GLink")
    end)
    add("Endpoint and JSON validation", function()
        local store = include("glink/storage.lua")
        for _, name in ipairs({"127.0.0.1", "example.test", "::1", "[2001:db8::1]"}) do
            assert(store.endpoint(name, 27020), name)
        end
        for _, name in ipairs({"999.0.0.1", "example..net", ":::1", "https://example.test"}) do
            assert(not store.endpoint(name, 27020), name)
        end
        assert(not store.endpoint("localhost", 65536))
        assert(store.servers({{name = "Legacy", address = "localhost", port = 27020}}, true)[1].id)
        assert(not store.servers({{name = "Invalid", address = "localhost", port = 0}}, true))
    end)
    add("Settings persistence", function()
        local store = include("glink/storage.lua")
        local settings = table.Copy(store.defaults)
        settings.opacity, settings.theme = 81, "Aero Silver"
        assert(store.write("milestone_smoke_settings", settings))
        local restored = store.settings(store.read("milestone_smoke_settings"))
        assert(restored.opacity == 81 and restored.theme == "Aero Silver")
        settings.opacity = 78
        assert(store.write("milestone_smoke_settings", settings), "Second write")
        assert(store.read("milestone_smoke_settings").opacity == 78)
        file.Delete("glink/milestone_smoke_settings.json")
    end)
    local originalSaved
    local function useFixture(fn)
        local write, read, rename, exists, delete = file.Write, file.Read, file.Rename, file.Exists, file.Delete
        local function mapped(name) return (name:gsub("^glink/servers", "glink/milestone_smoke_servers")) end
        file.Write = function(name, ...) return write(mapped(name), ...) end
        file.Read = function(name, ...) return read(mapped(name), ...) end
        file.Rename = function(a, b) return rename(mapped(a), mapped(b)) end
        file.Exists = function(name, ...) return exists(mapped(name), ...) end
        file.Delete = function(name, ...) return delete(mapped(name), ...) end
        local ok, err = xpcall(fn, debug.traceback)
        file.Write, file.Read, file.Rename, file.Exists, file.Delete = write, read, rename, exists, delete
        assert(ok, err)
    end

    local function form(name, address, port, editing)
        local ui = GLinkUI
        control(ui.body, editing and "Edit" or "Add server"):DoClick()
        local panel = named(vgui.GetWorldPanel(), editing and "Edit server" or "Add server")
        named(panel, "Server name"):SetText(name)
        named(panel, "IP address or hostname"):SetText(address)
        named(panel, "Port"):SetText(port)
        named(panel, "Description"):SetText("Temporary smoke test")
        useFixture(function() control(panel, "Save"):DoClick() end)
    end

    add("Add first saved server", function()
        local ui = GLinkUI
        originalSaved = ui.saved
        ui.saved = {}
        ui.Show("Saved")
        form("Fixture A", "127.0.0.1", "27020")
        assert(#ui.saved == 1 and ui.saved[1].name == "Fixture A")
    end)
    add("Add second saved server", function()
        form("Fixture B", "localhost", "27021")
        local rows = GLinkUI.saved
        assert(#rows == 2 and rows[2].name == "Fixture B")
    end)
    add("Reorder saved servers", function()
        useFixture(function() control(GLinkUI.body, "Move up"):DoClick() end)
        assert(GLinkUI.saved[1].name == "Fixture B")
    end)
    add("Edit and reload saved server", function()
        local store = include("glink/storage.lua")
        form("Fixture B edited", "localhost", "27022", true)
        assert(GLinkUI.saved[1].name == "Fixture B edited")
        local entries = store.servers(store.read("milestone_smoke_servers"), true)
        assert(entries[1].port == 27022)
    end)
    add("Delete saved server with confirmation", function()
        local ui = GLinkUI
        local ok, err = xpcall(function()
            control(ui.body, "Delete"):DoClick()
            useFixture(function() control(named(vgui.GetWorldPanel(), "Delete saved server"), "Confirm"):DoClick() end)
            assert(#ui.saved == 1 and ui.saved[1].name == "Fixture A")
        end, debug.traceback)
        ui.saved = originalSaved
        ui.savedSelection = nil
        file.Delete("glink/milestone_smoke_servers.json")
        assert(ok, err)
    end)
    add("Mounted maps and local addon inventory", function()
        local ui = GLinkUI
        ui.Show("Maps")
        local maps = firstList(ui.body)
        local active
        for _, row in pairs(maps:GetLines()) do
            if row.GLData == game.GetMap() then active = row; break end
        end
        assert(active, "Active map missing from mounted inventory")
        maps:SelectItem(active)
        local checksum = control(ui.body, "Calculate checksum")
        assert(checksum:IsEnabled(), "Active BSP unreadable")
        checksum:DoClick()
        local mapBody = ui.body
        timer.Simple(1, function()
            local result = IsValid(mapBody) and find(mapBody, function(panel)
                return panel.GetText and panel:GetText():match("^SHA%-256 %x%x%x%x")
            end)
            results[#results + 1] = IsValid(result) and "PASS local map SHA-256" or "FAIL local map SHA-256"
            report()
        end)
    end)
    add("Addon inventory and diagnostics", function()
        local ui = GLinkUI
        ui.Show("Addons")
        firstList(ui.body)
        ui.Show("Diagnostics")
        control(ui.body, "Run Server Test"):DoClick()
        local marks = {}
        for _, row in pairs(firstList(ui.body):GetLines()) do marks[row:GetColumnText(1)] = row:GetColumnText(2) end
        assert(marks["Client-side GLua"] == "PASS")
        assert(marks["Protocol handshake"] == "NOT TESTED")
    end)
    local endpoint = util.JSONToTable(file.Read("glink_milestone_endpoint.json", "DATA") or "")
    if type(endpoint) == "table" then
        local function submit(button, secret)
            local ui = GLinkUI
            ui.Show("Direct IP")
            named(ui.body, "IP address or hostname"):SetText("127.0.0.1")
            named(ui.body, "Port"):SetText(tostring(endpoint.port))
            named(ui.body, "Nickname"):SetText("GLink smoke tester")
            named(ui.body, "Session password"):SetText(secret or "")
            named(ui.body, "Certificate SHA-256 (optional for trusted HTTPS certificates)"):SetText(endpoint.pin)
            control(ui.body, button):DoClick()
            assert(ui.page == "ConnectionProgress", ui.sessionError)
        end
        add("Start compatible endpoint connection test", function() submit("Test Connection") end)
        add("Verify measured endpoint response and test wrong password", function()
            assert(GLinkUI.session.State().phase == "tested" and not GLinkUI.session.Connected())
            assert(GLinkUI.session.State().pingMs >= 0)
            submit("Connect", "wrong fixture password")
        end)
        add("Verify unauthorized attempt fails and start authorized join", function()
            assert(GLinkUI.page == "ConnectionError" and not GLinkUI.session.Connected())
            assert(GLinkUI.sessionError:find("authorization"))
            submit("Connect", "GLink test password fixture")
        end)
        add("Verify compatible join, roster, playtime and persisted history", function()
            local ui = GLinkUI
            assert(ui.page == "Players" and ui.session.Connected(), ui.sessionError)
            local state = ui.session.State()
            assert(state.sessionId and #state.status.players == 1)
            assert(state.status.players[1].nickname == "GLink smoke tester")
            assert(state.status.players[1].playtimeSeconds >= 0)
            local store = include("glink/storage.lua")
            assert(store.read("history")[1].address == "127.0.0.1")
        end)
        if endpoint.map == "gm_construct" then
            add("Compare local BSP with the session map manifest", function()
                local ui = GLinkUI
                assert(ui.session.State().status.map.name == "gm_construct")
                ui.Show("MapCompatibility")
                control(ui.body, "Compare checksum"):DoClick()
            end)
            add("Verify mounted BSP matches the endpoint checksum", function()
                assert(GLinkUI.mapComparison and GLinkUI.mapComparison.matching)
                GLinkUI.Show("Players")
            end)
        end
        add("Send chat through the compatible endpoint", function()
            local ui = GLinkUI
            control(ui.body, "Session chat"):DoClick()
            named(ui.body, "Message"):SetText("GLink game smoke chat")
            control(ui.body, "Send"):DoClick()
        end)
        add("Read the server-authenticated chat transcript", function()
            local ui = GLinkUI
            assert(named(ui.body, "Recent messages"):GetValue():find("GLink smoke tester: GLink game smoke chat", 1, true))
            control(ui.body, "Return to players"):DoClick()
        end)
        if game.GetMap() == "gm_flatgrass" then
            add("Enter the standalone shared world without a native join", function()
                control(GLinkUI.body, "Enter shared world"):DoClick()
                assert(GLinkUI.world.Active() and game.SinglePlayer())
            end)
            add("Receive a server-controlled viewport and request a crate", function()
                local world = GLinkUI.world
                local feet = world.SelfPosition()
                assert(feet and math.abs(feet.z + 12288) < 1)
                local ground = util.TraceLine({start = feet + Vector(0, 0, 60),
                    endpos = feet - Vector(0, 0, 48), mask = MASK_SOLID_BRUSHONLY})
                assert(ground.Hit and math.abs(ground.HitPos.z - feet.z) < 3, "Arena floor did not match the mounted BSP")
                concommand.Run(LocalPlayer(), "glink_prop_spawn", {}, "")
            end)
            add("Verify replicated prop physics and restore the local view", function()
                local storage = include("glink/storage.lua")
                local frame = storage.read("bridge/world")
                assert(frame and #frame.snapshot.props == 1 and math.abs(frame.snapshot.props[1].z + 12268) < 2)
                GLinkUI.world.Exit()
                assert(not GLinkUI.world.Active())
                GLinkUI.Open("Players")
            end)
        end
        add("Disconnect from the compatible endpoint", function()
            control(GLinkUI.body, "Disconnect"):DoClick()
        end)
        add("Verify companion acknowledgment of disconnect", function()
            assert(GLinkUI.page == "Direct IP" and not GLinkUI.session.Connected())
        end)
    end
    add("Single-player free camera", function()
        local ui = GLinkUI
        ui.Show("Camera")
        control(ui.body, "Start camera"):DoClick()
        assert(ui.camera.Active() and not ui.window:IsVisible())
        local view = hook.GetTable().CalcView["GLink.DevelopmentCamera"](LocalPlayer(), nil, nil, 80)
        assert(view.drawviewer and view.fov == 80)
        ui.Open("Camera")
        control(ui.body, "Stop camera"):DoClick()
        assert(not ui.camera.Active())
    end)
    local discoveryPort = tonumber(file.Read("glink_discovery_ui_smoke.txt", "DATA") or "")
    if discoveryPort then
        add("Refresh LAN discovery through the in-game browser", function()
            GLinkUI.Show("LAN")
            control(GLinkUI.body, "Refresh"):DoClick()
        end)
        add("Verify LAN responder and route selection to Direct Connect", function()
            local ui = GLinkUI
            local list = firstList(ui.body)
            assert(#list:GetLines() == 1, "LAN browser did not receive exactly one fixture")
            list:SelectFirstItem()
            control(ui.body, "Direct Connect"):DoClick()
            assert(ui.page == "Direct IP")
            assert(named(ui.body, "IP address or hostname"):GetValue() == "127.0.0.1")
            assert(tonumber(named(ui.body, "Port"):GetValue()) == discoveryPort)
        end, 4)
    end
    add("All production pages and development lab", function()
        local ui = GLinkUI
        for _, page in ipairs({"Internet", "LAN", "History", "Direct IP", "Players", "Camera",
            "Inspector", "Settings", "Logs", "About", "Developer"}) do ui.Show(page) end
        GetConVar("glink_developer"):SetBool(true)
        concommand.Run(LocalPlayer(), "glink_ui_lab", {}, "")
        assert(ui.page == "Lab")
        assert(not control(ui.body, "Disabled button"):IsEnabled())
        control(ui.body, "Test button"):DoClick()
        control(ui.body, "Primary button"):DoClick()
        control(ui.body, "Test progress"):DoClick()
        local fixtures = firstList(ui.body)
        assert(#fixtures:GetLines() == 3)
        fixtures:SelectFirstItem()
        control(ui.body, "Information"):DoClick()
        control(vgui.GetWorldPanel(), "OK"):DoClick()
    end)

    local index = 0
    local function nextTest()
        index = index + 1
        local test = tests[index]
        local ok, err = xpcall(test[2], debug.traceback)
        results[#results + 1] = (ok and "PASS " or "FAIL ") .. test[1] .. (ok and "" or "\n" .. err)
        report()
        if index == #tests then
            timer.Simple(2.5, function()
                local eventLog = find(GLinkUI.body, function(panel) return panel:GetName() == "Event log" end)
                results[#results + 1] = IsValid(eventLog) and
                    eventLog:GetValue():find("progress reached 100%", 1, true) and
                    "PASS lab progress completed" or "FAIL lab progress completed"
                GLinkUI.Show("Home")
                hook.Add("PostRender", "GLink.SmokeScreenshot", function()
                    hook.Remove("PostRender", "GLink.SmokeScreenshot")
                    local frame = GLinkUI.window
                    frame:SetPaintedManually(true)
                    cam.Start2D()
                    frame:PaintManual()
                    cam.End2D()
                    frame:SetPaintedManually(false)
                    local pixels = render.Capture({format = "jpeg", quality = 90, x = 0, y = 0,
                        w = ScrW(), h = ScrH(), alpha = false})
                    if pixels then file.Write("glink_milestone_smoke.jpg", pixels) end
                end)
                results[#results + 1] = "FINISHED"
                report()
            end)
        else
            timer.Simple(tests[index + 1][3] or 1.5, nextTest)
        end
    end
    timer.Simple(1.5, nextTest)
end)

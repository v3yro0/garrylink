local C = include("glink/components.lua")
local Storage = include("glink/storage.lua")
local saved, savedError = Storage.read("servers")
local preferences, settingsError = Storage.read("settings")
local validated = Storage.servers(saved, true)
local history = Storage.read("history")
local UI = {
    pages = {}, tabs = {}, logs = {}, version = "0.1.7", page = "Home",
    motto = "If others can't fix it, do it yourself.",
    saved = validated or Storage.servers(saved) or {}, settings = Storage.settings(preferences),
    history = Storage.servers(history) or {}, session = include("glink/session.lua"),
    camera = include("glink/camera.lua"),
    savedUnreadable = savedError or (saved ~= nil and validated == nil),
    settingsUnreadable = settingsError or (preferences ~= nil and type(preferences) ~= "table")
}
GLinkUI = UI
UI.content = include("glink/content.lua")(UI,C)
UI.world = include("glink/world.lua")(UI.session)
C.theme.apply(UI.settings)

function UI.Log(message)
    UI.logs[#UI.logs + 1] = os.date("%H:%M:%S") .. "  " .. message
    if #UI.logs > 200 then table.remove(UI.logs, 1) end
    if IsValid(UI.status) then UI.status:SetText(message) end
end

local function openPage(name)
    return function() UI.Show(name) end
end

function UI.Show(name)
    if not IsValid(UI.window) then return UI.Open(name) end
    if name == "Lab" and not GetConVar("glink_developer"):GetBool() then name = "Home" end
    if not UI.pages[name] then name = "Home" end
    UI.page = name
    for id, tab in pairs(UI.tabs) do tab.GLSelected = id == name end
    if IsValid(UI.body) then UI.body:Remove() end
    UI.body = C.scroll(UI.window)
    UI.body:Dock(FILL)
    local content = UI.body:GetCanvas()
    content:DockPadding(1, 1, 5, 0)
    UI.pages[name](content)
end

hook.Add("GLinkSessionLost", "GLink.SessionStatus", function(message)
    UI.Log(message)
    UI.sessionError = message
    if IsValid(UI.window) and UI.window:IsVisible() and (UI.page == "Players" or UI.page == "Chat") then
        UI.Show("ConnectionError")
    end
end)
hook.Add("GLinkWorldLost", "GLink.WorldStatus", function(message)
    UI.Log(message)
    UI.sessionError = message
    UI.Open("ConnectionError")
end)

function UI.Open(name)
    UI.session.EnsureBridge()
    if IsValid(UI.window) then
        UI.window:SetVisible(true)
        UI.window:MakePopup()
        if name then UI.Show(name) end
        return
    end
    local frame = C.window("GLink — Garry's Link", 850, 660)
    UI.window = frame
    local groups = {
        {{"Home", 65}, {"Internet", 85}, {"Saved", 78}, {"LAN", 65}, {"History", 75}, {"Direct IP", 85}},
        {{"Players", 75}, {"Addons", 76}, {"Maps", 73}, {"Diagnostics", 95}, {"Settings", 80}, {"About", 74}}
    }
    for _, group in ipairs(groups) do
        local items = {}
        for index, tab in ipairs(group) do
            items[index] = {tab[1], openPage(tab[1]), tab[2]}
        end
        local controls = C.actions(frame, items)
        for index, tab in ipairs(group) do UI.tabs[tab[1]] = controls[index] end
    end
    local status = vgui.Create("DLabel", frame)
    status:Dock(BOTTOM)
    status:SetTall(22)
    status:SetFont("GL.Small")
    status:SetTextColor(C.theme.ink)
    status:SetText("Disconnected | GLink " .. UI.version)
    UI.status = status
    UI.Show(name or UI.page)
end

local keyCodes = {F5 = KEY_F5, F6 = KEY_F6, F7 = KEY_F7, F8 = KEY_F8}
local function shortcutsAvailable()
    return not gui.IsGameUIVisible() and not gui.IsConsoleVisible() and not vgui.CursorVisible()
end

local cameraDown, inspectorDown, menuDown
hook.Add("Think", "GLink.ToolShortcuts", function()
    local cameraKey = input.IsKeyDown(keyCodes[UI.settings.key])
    local inspectorKey = input.IsKeyDown(keyCodes[UI.settings.inspector])
    local menuKey = input.IsKeyDown(KEY_RSHIFT)
    if menuKey and not menuDown and not gui.IsGameUIVisible() and not gui.IsConsoleVisible() then
        local focus=vgui.GetKeyboardFocus()
        local editing=IsValid(focus) and focus.IsEditing and focus:IsEditing()
        if not editing then
            if IsValid(UI.window) and UI.window:IsVisible() then UI.window:SetVisible(false)
            elseif not vgui.CursorVisible() then UI.Open() end
        end
    end
    if shortcutsAvailable() then
        if cameraKey and not cameraDown and not UI.world.Active() then UI.camera.Toggle() end
        if inspectorKey and not inspectorDown then UI.Open("Inspector") end
    end
    cameraDown, inspectorDown, menuDown = cameraKey, inspectorKey, menuKey
end)

include("glink/screens/general.lua")(UI, C, Storage, openPage)
include("glink/screens/servers.lua")(UI, C, Storage, openPage)
include("glink/screens/discovery.lua")(UI, C, Storage)
include("glink/screens/hosting.lua")(UI, C, Storage)
include("glink/screens/inventory.lua")(UI, C, Storage, openPage)
include("glink/screens/lab.lua")(UI, C, Storage, openPage)

return UI

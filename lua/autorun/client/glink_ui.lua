local UI = include("glink/ui.lua")

concommand.Add("glink_ui", function() UI.Open() end)

local developer = CreateClientConVar("glink_developer", "0", false, false, "Enable the GLink development lab", 0, 1)
concommand.Add("glink_ui_lab", function()
    if developer:GetBool() then
        UI.Open("Lab")
    else
        print("Enable the development lab with glink_developer 1.")
    end
end)

-- Supported in-game menu hook. The main menu runs in a separate Lua state.
hook.Add("PopulateMenuBar", "GLink.MenuBar", function(bar)
    bar:AddOrGetMenu("GLink"):AddOption("Open GLink", function() UI.Open() end)
end)

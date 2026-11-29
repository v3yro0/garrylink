-- Disposable single-player fixture. Only stage this file in a test installation.
local function record(s) file.Append("glink/gameplay.txt",s.."\n") end
local function find(panel, test)
    if test(panel) then return panel end
    for _,child in ipairs(panel:GetChildren()) do
        local match=find(child,test)
        if IsValid(match) then return match end
    end
end
hook.Add("InitPostEntity","GLink.ConstructSmoke",function()
    timer.Simple(2,function()
        local ui=GLinkUI
        record("Loaded "..ui.version.." on "..game.GetMap())
        if ui.version~="0.1.7" or game.GetMap()~="gm_construct" then return end
        ui.Open("Home")
        ui.OpenHost()
        local frame=find(vgui.GetWorldPanel(),function(p) return p:GetName()=="Add Server" end)
        find(frame,function(p) return p:GetName()=="Port" end):SetText(file.Read("glink/test-port.txt","DATA"))
        find(frame,function(p) return p.GetText and p:GetText()=="Start Server" end):DoClick()
        record("Requested Host and Play")
    end)
end)
hook.Add("GLinkWorldReady","GLink.ConstructSmoke",function()
    record("Host joined gm_construct")
    RunConsoleCommand("gm_spawn","models/props_junk/wood_crate001a.mdl")
end)
timer.Create("GLink.ConstructObserve",.25,0,function()
    if GLinkUI and GLinkUI.world.Active() and GLinkUI.world.RemoteCount()>=2 then
        record("PASS remote avatar and prop instantiated")
        timer.Remove("GLink.ConstructObserve")
    end
end)

local hooks,commands={},{}
local pressed,menu,console,focus=false,false,false,nil
local opens=0
KEY_RSHIFT,KEY_F5,KEY_F6,KEY_F7,KEY_F8=1,5,6,7,8
input={IsKeyDown=function(key)return key==KEY_RSHIFT and pressed end}
vgui={CursorVisible=function()return menu end,GetKeyboardFocus=function()return focus end}
gui={IsConsoleVisible=function()return console end,IsGameUIVisible=function()return false end}
hook={Add=function(_,id,fn)hooks[id]=fn end}
function IsValid(value)return type(value)=="table" end
concommand={Add=function(name,fn)commands[name]=fn end}
function CreateClientConVar()return {GetBool=function()return false end}end
function include(path)
    if path=="glink/ui.lua" then
        local ui=dofile("lua/glink/ui.lua")
        ui.Open=function()opens=opens+1;menu=true end
        return ui
    end
    if path=="glink/components.lua" then return {theme={apply=function()end}} end
    if path=="glink/storage.lua" then return {read=function()end,servers=function()return {}end,
        settings=function()return {key="F6",inspector="F7"}end} end
    if path=="glink/session.lua" or path=="glink/camera.lua" then return {} end
    return function()return {Active=function()return false end}end
end
dofile("lua/autorun/client/glink_ui.lua")
local function frame()hooks["GLink.ToolShortcuts"]()end
pressed=true;frame();frame()
assert(opens==1 and menu)
GLinkUI.window={IsVisible=function()return menu end,SetVisible=function(_,value)menu=value end}
pressed=false;frame();pressed=true;frame()
assert(opens==1 and not menu)
pressed=false;frame();console=true;pressed=true;frame()
assert(opens==1)
console=false;focus={IsEditing=function()return true end}
pressed=false;frame();pressed=true;frame()
assert(opens==1)
commands.glink_ui()
assert(opens==2)
local click
hooks["GLink.MenuBar"]({AddOrGetMenu=function()return {AddOption=function(_,_,fn)click=fn end}end})
click()
assert(opens==3)
print("PASS Right Shift opens and closes once per press, respects console and typing, and preserves the C menu and glink_ui")

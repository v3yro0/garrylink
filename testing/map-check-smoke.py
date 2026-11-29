"""Run Direct Connect's map check with the bytes of an installed gm_construct BSP."""
from pathlib import Path
from sys import argv
import hashlib
from lupa.lua51 import LuaRuntime

path = Path(argv[1])
assert path.name == "gm_construct.bsp"
bsp = path.read_bytes()
assert bsp.startswith(b"VBSP")
lua = LuaRuntime(encoding=None)
lua.globals()[b"bsp"] = bsp
lua.globals()[b"sha"] = lambda data: hashlib.sha256(data).hexdigest().encode()
lua.execute(b"""
FSASYNC_OK=0
local current="gm_flatgrass"
local state={sessionId="member",status={worldMap="gm_construct",map={name="gm_construct",sha256=sha(bsp)}}}
local disconnected,loaded,prepared=false,nil,nil
util={SHA256=sha}
file={Exists=function(p)return p=="maps/gm_construct.bsp" end,
    Size=function()return #bsp end,AsyncRead=function(p,_,fn) fn(p,"GAME",0,bsp);return 0 end}
game={SinglePlayer=function() return true end,GetMap=function()return current end}
function LocalPlayer() return {Nick=function()return "Host" end} end
function RunConsoleCommand(cmd,arg) assert(cmd=="changelevel"); loaded=arg end
hook={Add=function()end}
timer={Create=function(k,_,_,fn)if k=="GLink.MapChangeStart" then fn() end end}
include=function()return dofile("lua/glink/maps.lua") end
local ui={pages={},Log=function()end,Open=function()end,Show=function()end}
ui.session={Connected=function()return false end,Busy=function()return false end,State=function()return state end,
    Start=function(_,_,fn)fn(true,state);return true end,
    PrepareMap=function(map)prepared=map;return true end,Disconnect=function()disconnected=true end}
dofile("lua/glink/screens/servers.lua")(ui,{theme={}},{read=function()end},function()end)
ui.JoinHosted({port=27020,fingerprint=""})
assert(prepared=="gm_construct" and loaded=="gm_construct" and not disconnected)
state.status.map.sha256=string.rep("0",64);loaded=nil;prepared=nil
ui.JoinHosted({port=27020,fingerprint=""})
assert(disconnected and not loaded and not prepared)
""")
print("PASS actual gm_construct BSP validated, changelevel selected, mismatched SHA-256 rejected")

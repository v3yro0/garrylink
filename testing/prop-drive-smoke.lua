-- Run from the checkout with Lua 5.1 to exercise the owner-side GLua handler.
local hooks, receivers, clock = {}, {}, 10
local function noop() end
game={SinglePlayer=function() return true end}
hook={Add=function(_,id,callback) hooks[id]=callback end}
util={SHA256=function() return string.rep("a",64) end,AddNetworkString=noop}
timer={Create=noop}
concommand={Add=noop}
function CurTime() return clock end
function SysTime() return clock end
function IsValid(e) return type(e)=="table" end
function Vector(x,y,z)
    return {x=x,y=y,z=z,WithinAABox=function(v,lo,hi) return v.x>=lo.x and v.x<=hi.x end,
        DistToSqr=function(v,w) return (v.x-w.x)^2+(v.y-w.y)^2+(v.z-w.z)^2 end}
end
local input={}
local function read() return table.remove(input,1) end
net={Receive=function(id,callback) receivers[id]=callback end,ReadUInt=read,ReadString=read,
    ReadVector=read,ReadAngle=read,ReadBool=read}
engine={TickInterval=function() return .015 end}
local playerEntity={GetNW2Entity=function() return nil end}
player={GetHumans=function() return {playerEntity} end}
local physical={moving=true,position=Vector(2,0,0)}
function physical:IsMotionEnabled() return self.moving end
function physical:EnableMotion(value) self.moving=value end
function physical:GetPos() return self.position end
function physical:Wake() end
function physical:ComputeShadowControl(command) self.command=command end
local prop={key="",EntIndex=function() return 1 end,GetClass=function() return "prop_physics" end}
function prop:SetNW2String(_,key) self.key=key end
function prop:GetNW2String() return self.key end
function prop:GetPhysicsObject() return physical end
function prop:GetNW2Int(_,def) return self.authority or def end
function prop:SetNW2Int(_,value) self.authority=value end
dofile("lua/autorun/server/glink_props.lua")
hooks["GLink.TrackSandboxProp"](playerEntity,"",prop)
local function drive(position,freeze)
    input={1,prop.key,position,{p=0,y=70,r=0},freeze,7}
    receivers["GLink.PropDrive"](0,playerEntity)
    hooks["GLink.ApplyRemotePropDrives"]()
end
drive(Vector(100,0,0),false)
assert(physical.command.pos.x==100 and physical.command.angle.y==70)
assert(prop.authority==7)
assert(hooks["GLink.NativeGrab"](playerEntity,prop)==false)
drive(Vector(8,0,0),true)
assert(not physical.moving)
drive(Vector(150,0,0),false)
assert(physical.moving and physical.command.pos.x==150)
physical.command=nil
clock=11
hooks["GLink.ApplyRemotePropDrives"]()
assert(physical.command==nil)
print("PASS owner-side prop movement, rotation, freeze, local pickup exclusion and timeout")

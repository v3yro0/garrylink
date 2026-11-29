-- Run with Lua 5.1. Exercise the real playback path using instrumented engine objects.
local hooks,now,frame={},0,nil
local entsMade,plays,selected,poseValues,effects,decals={},0,nil,{},0,0
local function noop() end
hook={Add=function(_,id,fn) hooks[id]=fn end,Run=noop}
concommand={Add=noop}; net={Receive=noop,Start=noop,WriteBool=noop,WriteUInt=noop,WriteString=noop,WriteVector=noop,SendToServer=noop}
vgui={CursorVisible=function() return false end};gui={IsConsoleVisible=vgui.CursorVisible,IsGameUIVisible=vgui.CursorVisible}
input={IsKeyDown=vgui.CursorVisible};game={GetMap=function() return "gm_construct" end,SinglePlayer=function() return true end}
local mounted=false
file={Exists=function(path) return mounted or not path:find("missing",1,true) end,Delete=noop}
util={IsValidModel=file.Exists,PrecacheModel=noop,Effect=function()effects=effects+1 end,Decal=function()decals=decals+1 end}
function EffectData()return {SetOrigin=noop,SetNormal=noop} end
function Material() return {IsError=function() return false end} end
function SysTime() return now end
function RealFrameTime() return .016 end
function EyeAngles() return {y=0} end
function LocalPlayer() return {} end
function IsValid(e) return e and e.valid end
math.NormalizeAngle=function(v) return v end
math.AngleDifference=function(a,b) return a-b end
math.Clamp=function(v,low,high)return math.min(high,math.max(v,low)) end
local vectorMeta={__add=function(a,b)return Vector(a.x+b.x,a.y+b.y,a.z+b.z)end,
    __sub=function(a,b)return Vector(a.x-b.x,a.y-b.y,a.z-b.z)end,
    __mul=function(v,s)return Vector(v.x*s,v.y*s,v.z*s)end}
function Vector(x,y,z)
    return setmetatable({x=x,y=y,z=z,LengthSqr=function(v)return v.x*v.x+v.y*v.y+v.z*v.z end,
        DistToSqr=function(v,w)return (v.x-w.x)^2+(v.y-w.y)^2+(v.z-w.z)^2 end,Angle=function()return {y=0} end},vectorMeta)
end
function Angle(p,y,r)return {p=p,y=y,r=r} end
function LerpVector(t,a,b)return Vector(a.x+(b.x-a.x)*t,a.y+(b.y-a.y)*t,a.z+(b.z-a.z)*t) end
function LerpAngle(t,a,b)return Angle(0,a.y+(b.y-a.y)*t,0) end
function WorldToLocal(position,angle,root) return position-root,angle end
function LocalToWorld(position,angle,root,orientation)
    local r=math.rad(orientation.y)
    return root+Vector(position.x*math.cos(r)-position.y*math.sin(r),position.x*math.sin(r)+position.y*math.cos(r),position.z),
        Angle(0,angle.y+orientation.y,0)
end
local physicalParts={}
function ClientsideRagdoll(model)
    local rag=ClientsideModel(model)
    rag.GetPos=function()return Vector(0,0,0) end
    rag.GetAngles=function()return Angle(0,0,0) end
    rag.GetPhysicsObjectCount=function()return 2 end
    rag.TranslatePhysBoneToBone=function(_,i)return 11-i end
    rag.GetBoneName=function(_,i)return i==11 and "Chest" or "Pelvis" end
    for i=0,1 do
        local part={valid=true,GetPos=function()return Vector(i,0,5)end,GetAngles=rag.GetAngles,
            SetPos=function(self,p)self.pos=p end,SetAngles=function(self,a)self.ang=a end,
            EnableMotion=noop,EnableCollisions=noop}
        physicalParts[i]=part
    end
    rag.GetPhysicsObjectNum=function(_,i)return physicalParts[i] end
    return rag
end
ACT_HL2MP_RUN_PISTOL=20
function ClientsideModel(model)
    local ent={valid=true,model=model,SetPos=function(e,x)e.pos=x end,SetAngles=noop,
        GetModel=function(e)return e.model end,GetMaterials=function()return {} end,
        SkinCount=function()return 8 end,GetNumBodyGroups=function()return 8 end,GetBodygroupCount=function()return 8 end,
        SetSkin=function(e,n)e.skin=n end,SetBodygroup=function(e,i,n)e.group=n end,
        SetPoseParameter=function(_,k,v)poseValues[k]=v end,LookupSequence=function()return -1 end,
        SelectWeightedSequence=function(_,a) selected=a;return 8 end,ResetSequence=function(e,n)e.seq=n end,
        SetCycle=noop,FrameAdvance=noop,SetPlaybackRate=noop,AddCallback=noop,SetParent=noop,AddEffects=noop,SetNoDraw=noop,
        Remove=function(e)e.valid=false end}
    entsMade[model]=ent
    return ent
end
sound={Play=function()plays=plays+1 end}
local state={sessionId="self",status={worldMap="gm_construct"}}
include=function()return {read=function()return {sessionId="self",snapshot=frame} end} end
local session={Connected=function()return true end,State=function()return state end}
local world=dofile("lua/glink/world.lua")(session)
assert(world.Enter())
local model="models/player/community (blue).mdl"
local pose={key="remote",model=model,position={x=0,y=0,z=0},angles={x=0,y=0,z=0},velocity={x=30,y=0,z=0},
    weapon="models/weapons/w_physics.mdl",weaponClass="weapon_physgun",pitch=15,animation="reference",skin=2,groups={3},hold="pistol",
    color={x=.2,y=.4,z=.6},sounds={{id=1,path="weapons/test.wav",position={x=0,y=0,z=0},pitch=100,volume=1}}}
frame={tick=1,sequence=1,players={{id="self",x=0,y=0,z=0,yaw=0},{id="remote",x=0,y=0,z=0,yaw=0,avatar=pose}},entities={}}
hooks["GLink.WorldClient"]()
assert(entsMade[model].skin==2 and entsMade[model].group==3 and entsMade[model].seq==8)
assert(entsMade[model]:GetPlayerColor().y==.4)
assert(selected==20 and poseValues.move_x==1 and poseValues.aim_pitch==15 and plays==1)
assert(entsMade[pose.weapon].skin==1)
now=.1;frame.tick=2;pose.position.x=10;hooks["GLink.WorldClient"]()
now=.17;frame.tick=3;pose.position.x=20;hooks["GLink.WorldClient"]()
assert(entsMade[model].pos.x>0 and entsMade[model].pos.x<20 and plays==1)
pose.weaponClass="weapon_physcannon";now=.24;frame.tick=4;hooks["GLink.WorldClient"]()
assert(entsMade[pose.weapon].skin==0)
now=20;frame.tick=5;pose.model="models/player/missing.mdl";hooks["GLink.WorldClient"]()
assert(world.Active() and world.Missing()[pose.model] and not entsMade[model].valid and not entsMade[pose.model])
assert(entsMade["models/player/kleiner.mdl"].valid and entsMade["models/player/kleiner.mdl"].seq==8)
mounted=true;now=20.1;frame.tick=6;hooks["GLink.WorldClient"]()
assert(entsMade[pose.model].valid and not world.Missing()[pose.model] and not entsMade["models/player/kleiner.mdl"].valid)
print("PASS custom model, skin, bodygroups, color, stock fallback, restoration after mount, interpolation, sounds and weapon skins")
local origin={x=45,y=2,z=3}
local aim={x=1,y=0,z=0}
frame.effects={{id=1,kind="hit",source="remote",target="self",position=origin,normal=aim},
    {id=2,kind="death",source="self",target="remote",position=origin,normal=aim},
    {id=3,kind="impact",source="remote",position=origin,normal=aim},
    {id=4,kind="impact",source="self",position=origin,normal=aim}}
now=20.2;frame.tick=7;hooks["GLink.WorldClient"]()
assert(effects==3 and decals==1 and plays==3)
now=20.3;frame.tick=8;hooks["GLink.WorldClient"]()
assert(effects==3 and decals==1 and plays==3)
print("PASS incoming and outgoing blood and sounds, remote impact, and repeated snapshot deduplication")
pose.dead,pose.ragdoll,pose.position,pose.angles=true,true,{x=100,y=200,z=5},{x=0,y=90,z=0}
pose.bones={{index=0,name="Pelvis",position={x=4,y=0,z=3},angles={x=0,y=5,z=0}},
    {index=1,name="Chest",position={x=9,y=0,z=10},angles={x=0,y=10,z=0}}}
now=20.4;frame.tick=9;hooks["GLink.WorldClient"]()
assert(math.abs(physicalParts[1].pos.y-204)<.01 and physicalParts[1].pos.z==8 and physicalParts[1].ang.y==95)
assert(math.abs(physicalParts[0].pos.y-209)<.01 and physicalParts[0].pos.z==15 and physicalParts[0].ang.y==100)
print("PASS ragdoll parts match by name with swapped physics indices and apply rotated root-local transforms")

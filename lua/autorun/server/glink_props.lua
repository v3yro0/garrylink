-- Only a local Sandbox host may publish its own physics props.
if not game.SinglePlayer() then return end
local props = {}
local function track(ply, model, ent)
    if not IsValid(ply) or not IsValid(ent) then return end
    local class=ent:GetClass()
    if class~="prop_physics" and class~="prop_ragdoll" then return end
    local key = util.SHA256(tostring(SysTime()) .. "|" .. ent:EntIndex()):sub(1, 32)
    ent:SetNW2String("GLinkProp", key)
    props[ent] = true
end
hook.Add("PlayerSpawnedProp","GLink.TrackSandboxProp",track)
hook.Add("PlayerSpawnedRagdoll","GLink.TrackSandboxRagdoll",track)
util.AddNetworkString("GLink.RagdollPose")
local function publishRagdoll(ent,recipient)
    local position,rotation=ent:GetPos(),ent:GetAngles()
    local parts,seen={},{}
    for index=0,math.min(ent:GetPhysicsObjectCount(),24)-1 do
        local phys=ent:GetPhysicsObjectNum(index)
        local bone=ent:TranslatePhysBoneToBone(index)
        local name=bone and bone>=0 and ent:GetBoneName(bone)
        if IsValid(phys) and name and name~="__INVALIDBONE__" and #name<=96 and not seen[name] then
            local pos,ang=WorldToLocal(phys:GetPos(),phys:GetAngles(),position,rotation)
            if math.abs(pos.x)<=192 and math.abs(pos.y)<=192 and math.abs(pos.z)<=192 then
                parts[#parts+1]={name=name,index=index,position=pos,angles=ang}
                seen[name]=true
            end
        end
    end
    if #parts==0 then return end
    net.Start("GLink.RagdollPose",true)
    net.WriteString(ent:GetNW2String("GLinkProp"))
    net.WriteVector(position);net.WriteAngle(rotation);net.WriteUInt(#parts,5)
    for _,part in ipairs(parts) do
        net.WriteUInt(part.index,5);net.WriteString(part.name);net.WriteVector(part.position);net.WriteAngle(part.angles)
    end
    net.Send(recipient)
end
timer.Create("GLink.PropPhysics", .1, 0, function()
    local recipient=player.GetHumans()[1]
    local sent=0
    for ent in pairs(props) do
        if not IsValid(ent) then props[ent] = nil
        else
            local phys = ent:GetPhysicsObject()
            if IsValid(phys) then
                ent:SetNW2Bool("GLinkFrozen", not phys:IsMotionEnabled())
                ent:SetNW2Vector("GLinkSpin", phys:GetAngleVelocity())
                ent:SetNW2Vector("GLinkVelocity", phys:GetVelocity())
                if sent<6 and IsValid(recipient) and ent:GetClass()=="prop_ragdoll" then
                    publishRagdoll(ent,recipient)
                    sent=sent+1
                end
            end
        end
    end
end)

concommand.Add("glink_native_prop_push", function(ply)
    if not IsValid(ply) then return end
    local tr = ply:GetEyeTrace()
    if not props[tr.Entity] or tr.HitPos:DistToSqr(ply:EyePos()) > 160*160 then return end
    local phys = tr.Entity:GetPhysicsObject()
    if IsValid(phys) and phys:IsMotionEnabled() then
        phys:ApplyForceCenter((ply:GetAimVector()*270 + Vector(0,0,135))*phys:GetMass())
    end
end)

-- Local game integration is active only while its single-player client is in a GLink world.
util.AddNetworkString("GLink.NativeWorld")
util.AddNetworkString("GLink.SharedNpc")
local sharedClasses = {npc_zombie=true,npc_fastzombie=true,npc_headcrab=true}
local pendingNpcs = {}
local sharedNpcHost = false
util.AddNetworkString("GLink.PropDrive")
local remoteDrives = {}
net.Receive("GLink.PropDrive",function(_, ply)
    if not game.SinglePlayer() or not IsValid(ply) then return end
    local count = net.ReadUInt(3)
    local commands = {}
    for _=1,count do
        local key,position,angles,frozen = net.ReadString(),net.ReadVector(),net.ReadAngle(),net.ReadBool()
        local authority = net.ReadUInt(31)
        if #key == 32 and key:match("^%x+$") and
            position:WithinAABox(Vector(-32768,-32768,-32768),Vector(32768,32768,32768)) then
            local previous = remoteDrives[key]
            commands[key] = {position=position,angles=angles,frozen=frozen,authority=authority,expires=CurTime()+.55,
                offsets=previous and previous.authority==authority and previous.offsets or nil}
        end
    end
    remoteDrives = commands
end)
hook.Add("Think","GLink.ApplyRemotePropDrives",function()
    if not next(remoteDrives) then return end
    local ply = player.GetHumans()[1]
    for ent in pairs(props) do
        if IsValid(ent) then
            local drive = remoteDrives[ent:GetNW2String("GLinkProp","")]
            if drive and drive.expires>=CurTime() and (not IsValid(ply) or ply:GetNW2Entity("GLinkGrab")~=ent) then
                local phys = ent:GetPhysicsObject()
                if IsValid(phys) then
                    if ent:GetNW2Int("GLinkAuthority",0)~=drive.authority then ent:SetNW2Int("GLinkAuthority",drive.authority) end
                    local function push(part,pos,ang)
                        if drive.frozen and part:GetPos():DistToSqr(pos)<16*16 then
                            if part:IsMotionEnabled() then part:EnableMotion(false) end
                            return
                        end
                        if not part:IsMotionEnabled() then part:EnableMotion(true) end
                        part:Wake()
                        part:ComputeShadowControl({secondstoarrive=.085,pos=pos,angle=ang,maxangular=720,maxangulardamp=1800,
                            maxspeed=850,maxspeeddamp=1400,dampfactor=.8,teleportdistance=0,deltatime=engine.TickInterval()})
                    end
                    if ent:GetClass()=="prop_ragdoll" then
                        if not drive.offsets then
                            drive.offsets={}
                            for index=0,math.min(24,ent:GetPhysicsObjectCount())-1 do
                                local part=ent:GetPhysicsObjectNum(index)
                                if IsValid(part) then
                                    local pos,ang=WorldToLocal(part:GetPos(),part:GetAngles(),ent:GetPos(),ent:GetAngles())
                                    drive.offsets[index]={pos,ang}
                                end
                            end
                        end
                        for index,offset in pairs(drive.offsets) do
                            local part=ent:GetPhysicsObjectNum(index)
                            if IsValid(part) then
                                local pos,ang=LocalToWorld(offset[1],offset[2],drive.position,drive.angles)
                                push(part,pos,ang)
                            end
                        end
                    else
                        push(phys,drive.position,drive.angles)
                    end
                end
            elseif drive then remoteDrives[ent:GetNW2String("GLinkProp","")] = nil end
        end
    end
end)
local targets, untilTime, nextRelations, previousHealth = {}, 0, 0, nil
local networkDeath
hook.Add("PlayerDeathSound","GLink.SuppressDuplicateDeathSound",function(ply)
    if networkDeath==ply then return true end
end)
local function clearTargets()
    for id, ent in pairs(targets) do if IsValid(ent) then ent:Remove() end; targets[id] = nil end
end
net.Receive("GLink.NativeWorld", function(_, ply)
    if not game.SinglePlayer() or not IsValid(ply) then return end
    if not net.ReadBool() then untilTime = 0; previousHealth=nil; remoteDrives={}; sharedNpcHost=false; clearTargets(); return end
    untilTime = CurTime() + 5
    local lifeAction,health = net.ReadUInt(2),net.ReadUInt(7)
    if health>100 then return end
    if lifeAction == 1 and ply:Alive() then
        networkDeath=ply
        ply:Kill()
        networkDeath=nil
    elseif lifeAction == 2 and not ply:Alive() then ply:Spawn() end
    if previousHealth~=health and health>0 and ply:Alive() then ply:SetHealth(health) end
    previousHealth=health
    local count, seen = net.ReadUInt(6), {}
    if count > 31 then return end
    for _ = 1, count do
        local id, pos = net.ReadString(), net.ReadVector()
        if #id == 32 and id:match("^%x+$") and pos:WithinAABox(Vector(-32768,-32768,-32768),Vector(32768,32768,32768)) then
            local ent = targets[id]
            if not IsValid(ent) then
                ent = ents.Create("npc_bullseye")
                if IsValid(ent) then
                    ent:SetPos(pos)
                    ent:SetKeyValue("spawnflags","65536")
                    ent:Spawn()
                    ent:SetNoDraw(true)
                    ent:SetNotSolid(true)
                    targets[id] = ent
                end
            end
            if IsValid(ent) then ent:SetPos(pos); seen[id] = true end
        end
    end
    sharedNpcHost = net.BytesLeft() > 0 and net.ReadBool() or false
    for id, ent in pairs(targets) do
        if not seen[id] then if IsValid(ent) then ent:Remove() end; targets[id] = nil end
    end
    if CurTime() >= nextRelations and next(targets) then
        nextRelations = CurTime() + 1
        for _, npc in ipairs(ents.FindByClass("npc_*")) do
            if npc:IsNPC() and npc:GetClass() ~= "npc_bullseye" and npc:Disposition(ply) == D_HT then
                for _, target in pairs(targets) do
                    npc:AddEntityRelationship(target,D_HT,1)
                    if npc:Visible(target) then npc:UpdateEnemyMemory(target,target:GetPos()) end
                end
            end
        end
    end
end)
hook.Add("PlayerSpawnedNPC","GLink.OfferSharedNpc",function(ply,ent)
    if not sharedNpcHost or untilTime < CurTime() or not IsValid(ent) or not sharedClasses[ent:GetClass()] then return end
    local key = util.SHA256(tostring(SysTime()).."|npc|"..ent:EntIndex()):sub(1,32)
    pendingNpcs[key]=ent
    net.Start("GLink.SharedNpc")
    net.WriteString(key); net.WriteString(ent:GetClass()); net.WriteVector(ent:GetPos())
    net.Send(ply)
    timer.Simple(6,function() pendingNpcs[key]=nil end)
end)
net.Receive("GLink.SharedNpc",function(_,ply)
    if not IsValid(ply) or not sharedNpcHost then return end
    local key=net.ReadString()
    local ent=pendingNpcs[key]
    pendingNpcs[key]=nil
    if IsValid(ent) then ent:Remove() end
end)
timer.Create("GLink.TargetCleanup",1,0,function()
    if CurTime() > untilTime and next(targets) then clearTargets() end
end)
local shotId = 0
hook.Add("EntityFireBullets","GLink.NativeShot",function(ent, data)
    if ent:IsWeapon() then ent=ent:GetOwner() end
    if CurTime() > untilTime or not IsValid(ent) or not ent:IsPlayer() then return end
    local tr = util.TraceLine({start=data.Src, endpos=data.Src + data.Dir:GetNormalized()*8192, mask=MASK_SHOT,
        filter=function(hit) return hit~=ent and hit:GetClass()~="npc_bullseye" end})
    shotId = shotId + 1
    ent:SetNW2Int("GLinkShotId",shotId)
    ent:SetNW2Vector("GLinkShotEnd",tr.HitPos)
    ent:SetNW2Vector("GLinkShotStart",data.Src)
    ent:SetNW2Bool("GLinkShotSurface",tr.Hit)
end)
hook.Add("PhysgunPickup","GLink.NativeGrab",function(ply, ent)
    local drive = remoteDrives[ent:GetNW2String("GLinkProp","")]
    if drive and drive.expires >= CurTime() then return false end
end)
hook.Add("OnPhysgunPickup","GLink.NativeGrabbed",function(ply,ent) ply:SetNW2Entity("GLinkGrab",ent) end)
hook.Add("PhysgunDrop","GLink.NativeDrop",function(ply) ply:SetNW2Entity("GLinkGrab",NULL) end)

util.AddNetworkString("GLink.NativeSound")
hook.Add("EntityEmitSound","GLink.NativeSound",function(info)
    if untilTime <= CurTime() then return end
    local ply=player.GetHumans()[1]
    if not IsValid(ply) or not IsValid(info.Entity) or (info.Entity~=ply and info.Entity~=ply:GetActiveWeapon() and not props[info.Entity]) then return end
    local path=info.SoundName or ""
    if #path>160 or not (path:lower():EndsWith(".wav") or path:lower():EndsWith(".mp3")) then return end
    net.Start("GLink.NativeSound",true)
    net.WriteString(path); net.WriteVector(info.Entity:GetPos())
    net.WriteUInt(math.Clamp(info.Pitch or 100,30,200),8); net.WriteFloat(math.Clamp(info.Volume or 1,0,1))
    net.Send(ply)
end)

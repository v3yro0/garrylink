local Storage = include("glink/storage.lua")

return function(session)
    local World = {}
    local active, own, started, lastSnapshot, nextSample
    local sequence, actionId, pendingAction = 0, 0, nil
    local bodies = {}
    local offerAt, previousInput, fullAt = 0,nil,0
    local sounds, soundId, played, missing = {}, 0, {}, {}
    local lastLife, lastHealth, nextNative = nil,nil,0
    local initialShot = 0
    local remoteGrab, reloadHeld, predictedGrab, localGrabRequest
    local lastEffect
    local nativeRagdolls = {}
    local sharedNpcHost, pendingNpcs = false, {}
    local npcModels = {npc_zombie="models/zombie/classic.mdl",npc_fastzombie="models/zombie/fast.mdl",
        npc_headcrab="models/headcrabclassic.mdl"}
    local lastThink
    local lastTick = -1
    local firstSequence
    local sampleCount, measuredHz, measureStart = 0, 0, 0

    local function clear()
        for _, body in pairs(bodies) do
            if IsValid(body.weapon) then body.weapon:Remove() end
            if IsValid(body.entity) then body.entity:Remove() end
        end
        bodies = {}
    end

    function World.RemoteCount() return table.Count(bodies) end
    function World.Active() return active ~= nil end
    function World.SelfPosition() return own end

    function World.Exit()
        if not active then return end
        active, own, pendingAction, World.target = nil, nil, nil, nil
        remoteGrab, predictedGrab, localGrabRequest, World.driving, lastEffect = nil, nil, nil, nil, nil
        sharedNpcHost, pendingNpcs = false, {}
        nativeRagdolls={}
        file.Delete("glink/bridge/world-input.json")
        clear()
        sounds, played, missing, lastLife, lastHealth = {}, {}, {}, nil,nil
        net.Start("GLink.NativeWorld"); net.WriteBool(false); net.SendToServer()
    end

    function World.Enter()
        if active then return true end
        local state = session.State()
        if not session.Connected() or not state or not state.status or not state.status.worldMap then
            return false, "Connect to a GLink world server first."
        end
        if not game.SinglePlayer() or game.GetMap() ~= state.status.worldMap then
            return false, "Start " .. state.status.worldMap .. " in single-player, then connect to this GLink server."
        end
        active = state.sessionId
        sharedNpcHost = state.hostSimulation == true
        started, lastSnapshot, nextSample = SysTime(), SysTime(), 0
        lastTick, firstSequence = -1, sequence + 1
        sampleCount, measuredHz, measureStart = 0, 0, SysTime()
        own, offerAt, previousInput, lastEffect = nil, 0, nil, nil
        initialShot = IsValid(LocalPlayer()) and LocalPlayer():GetNW2Int("GLinkShotId",0) or 0
        return true
    end

    local function queue(action)
        if not active or pendingAction then return end
        if action == "spawn" then RunConsoleCommand("gm_spawn", "models/props_junk/wood_crate001a.mdl"); return end
        if action == "push" then RunConsoleCommand("glink_native_prop_push"); return end
        actionId = actionId + 1
        pendingAction = action
    end

    concommand.Add("glink_prop_spawn", function() queue("spawn") end)
    concommand.Add("glink_prop_push", function() queue("push") end)

    local function panelOpen()
        return vgui.CursorVisible() or gui.IsGameUIVisible() or gui.IsConsoleVisible()
    end

    local function axis(key)
        return input.IsKeyDown(key) and 1 or 0
    end

    local function triple(v) return {x = v.x, y = v.y, z = v.z} end
    net.Receive("GLink.RagdollPose",function()
        local key,pos,ang,count=net.ReadString(),net.ReadVector(),net.ReadAngle(),net.ReadUInt(5)
        if not active or #key~=32 or count>24 then return end
        local parts={}
        for index=1,count do
            local id,name,partPos,partAng=net.ReadUInt(5),net.ReadString(),net.ReadVector(),net.ReadAngle()
            parts[index]={index=id,name=name,position=triple(partPos),angles={x=partAng.p,y=partAng.y,z=partAng.r}}
        end
        nativeRagdolls[key]={position=triple(pos),angles={x=ang.p,y=ang.y,z=ang.r},bones=parts,time=SysTime()}
    end)
    net.Receive("GLink.SharedNpc",function()
        local id,class,pos=net.ReadString(),net.ReadString(),net.ReadVector()
        if active and sharedNpcHost and npcModels[class] and #id==32 and table.Count(pendingNpcs)<16 then
            pendingNpcs[id]={id=id,class=class,position=triple(pos),expires=SysTime()+5}
        end
    end)
    local function capture(ent, key)
        local a = ent:GetAngles()
        return {key = key, model = ent:GetModel(), position = triple(ent:GetPos()),
            angles = {x = a.p, y = a.y, z = a.r}, skin = ent:GetSkin(),
            velocity = triple(ent:GetVelocity()), spin = {x=0,y=0,z=0}, frozen = false}
    end

    local function modelPath(path)
        return type(path)=="string" and #path<=180 and path:lower():match("^models/.+%.mdl$") and
            not path:find('[%c\\:?*"<>|]') and not path:find("..",1,true) and not path:find("//",1,true)
    end

    local function bonePose(ent,limit)
        local bones,seen={},{}
        local origin,rotation=ent:GetPos(),ent:GetAngles()
        for physIndex=0,math.min(ent:GetPhysicsObjectCount(),limit)-1 do
            local bone=ent:TranslatePhysBoneToBone(physIndex)
            local phys=ent:GetPhysicsObjectNum(physIndex)
            local name=bone and bone>=0 and ent:GetBoneName(bone)
            if IsValid(phys) and name and name~="__INVALIDBONE__" and #name<=96 and not seen[name] then
                local pos,ang=WorldToLocal(phys:GetPos(),phys:GetAngles(),origin,rotation)
                if math.abs(pos.x)<=192 and math.abs(pos.y)<=192 and math.abs(pos.z)<=192 then
                    bones[#bones+1]={index=physIndex,name=name,position=triple(pos),angles={x=ang.p,y=ang.y,z=ang.r}}
                    seen[name]=true
                end
            end
        end
        return #bones>0 and bones or nil
    end

    local localProps, scanAt = {}, 0
    local function entities(now)
        if now >= scanAt then
            scanAt = now + .4
            for key,pose in pairs(nativeRagdolls) do if now-pose.time>1 then nativeRagdolls[key]=nil end end
            localProps = {}
            local tracked=ents.FindByClass("prop_physics")
            for _,rag in ipairs(ents.FindByClass("prop_ragdoll")) do tracked[#tracked+1]=rag end
            for _, ent in ipairs(tracked) do
                if ent:GetNW2String("GLinkProp") ~= "" then
                    localProps[#localProps + 1] = ent
                    if #localProps == 6 then break end
                end
            end
        end
        local rows = {}
        for _, ent in ipairs(localProps) do
            if IsValid(ent) and modelPath(ent:GetModel()) then
                local row = capture(ent, ent:GetNW2String("GLinkProp"))
                if ent:GetClass()=="prop_ragdoll" then
                    local pose=nativeRagdolls[row.key]
                    row.ragdoll=true
                    if pose then row.position,row.angles,row.bones=pose.position,pose.angles,pose.bones
                    else row.bones=bonePose(ent,24) end
                end
                row.authority=ent:GetNW2Int("GLinkAuthority",0)
                row.frozen = ent:GetNW2Bool("GLinkFrozen")
                row.spin = triple(ent:GetNW2Vector("GLinkSpin"))
                row.velocity = triple(ent:GetNW2Vector("GLinkVelocity"))
                rows[#rows + 1] = row
            end
        end
        return #rows > 0 and rows or nil
    end

    local function queueSound(path, pos, pitch, volume, realm)
        if not active then return end
        path=string.lower(path or "")
        if #path > 160 or path:find("..",1,true) or not path:match("^[%w/_.%-]+%.[%w]+$") or not (path:EndsWith(".wav") or path:EndsWith(".mp3")) then return end
        for _,cue in ipairs(sounds) do
            if cue.realm ~= realm and cue.path == path and SysTime()-cue.at < .12 then return end
        end
        soundId = soundId + 1
        sounds[#sounds+1] = {id=soundId, path=path, position=triple(pos), pitch=math.Clamp(pitch or 100,30,200), volume=math.Clamp(volume or 1,0,1), at=SysTime(),realm=realm}
        if #sounds > 4 then table.remove(sounds,1) end
    end
    hook.Add("EntityEmitSound","GLink.LocalSounds",function(info)
        if not active then return end
        local ply, ent=LocalPlayer(),info.Entity
        if not IsValid(ply) or not IsValid(ent) or (ent~=ply and ent~=ply:GetActiveWeapon() and ent:GetNW2String("GLinkProp","")=="") then return end
        queueSound(info.SoundName,ent:GetPos(),info.Pitch,info.Volume,"client")
    end)
    net.Receive("GLink.NativeSound",function()
        local path,pos,pitch,volume=net.ReadString(),net.ReadVector(),net.ReadUInt(8),net.ReadFloat()
        queueSound(path,pos,pitch,volume,"server")
    end)
    local function sample(now)
        if now < nextSample then return end
        nextSample = now + .05
        local control = not panelOpen()
        sequence = sequence + 1
        local request = {
            map = game.GetMap(), sequence = sequence, yaw = math.NormalizeAngle(EyeAngles().y),
            forward = control and axis(KEY_W) - axis(KEY_S) or 0,
            right = control and axis(KEY_D) - axis(KEY_A) or 0,
            jump = control and input.IsKeyDown(KEY_SPACE) or false,
            action = pendingAction, actionId = pendingAction and actionId or 0
        }
        local ply = LocalPlayer()
        if not IsValid(ply) then return end
        local avatar = capture(ply, active)
        if not modelPath(avatar.model) then return end
        avatar.angles.y = (ply:GetRenderAngles() or ply:GetAngles()).y
        avatar.pitch = math.Clamp(math.NormalizeAngle(ply:EyeAngles().p), -90, 90)
        avatar.animation = ply:GetSequenceName(ply:GetSequence())
        avatar.cycle = math.Clamp(ply:GetCycle(), 0, 1)
        avatar.crouching, avatar.airborne = ply:Crouching(), not ply:OnGround()
        local groups = {}
        for i = 0, math.min(ply:GetNumBodyGroups(), 32) - 1 do groups[i + 1] = ply:GetBodygroup(i) end
        if #groups > 0 then avatar.groups = groups end
        local color=ply:GetPlayerColor()
        avatar.color={x=math.Clamp(color.x,0,1),y=math.Clamp(color.y,0,1),z=math.Clamp(color.z,0,1)}
        local reload=control and ply:KeyDown(IN_RELOAD)
        local reloadPressed=reload and not reloadHeld
        reloadHeld=reload
        local weapon = ply:GetActiveWeapon()
        if IsValid(weapon) then
            local model = weapon:GetWeaponWorldModel()
            if modelPath(model) then avatar.weapon = model end
            avatar.weaponClass, avatar.hold = weapon:GetClass(), weapon:GetHoldType()
            if not (avatar.hold or ""):match("^[%w_]+$") then avatar.hold = nil end
            if not avatar.weaponClass:match("^[%w_]+$") then avatar.weaponClass = nil end
            avatar.weaponSkin = math.Clamp(weapon:GetSkin() or 0,0,255)
            local tint=ply:GetWeaponColor()
            avatar.tint={x=math.Clamp(tint.x,0,1),y=math.Clamp(tint.y,0,1),z=math.Clamp(tint.z,0,1)}
            if avatar.weaponClass == "weapon_physgun" and control and ply:Alive() and
                (ply:KeyDown(IN_ATTACK) or reloadPressed or remoteGrab and remoteGrab.unfreezeUntil and now<remoteGrab.unfreezeUntil) then
                local trace = ply:GetEyeTrace()
                avatar.beam = triple(trace.HitPos)
                local grab = ply:GetNW2Entity("GLinkGrab")
                if IsValid(grab) then
                    remoteGrab = nil
                    avatar.beam = triple(grab:WorldSpaceCenter())
                    local id = grab:GetNW2String("GLinkProp","")
                    if #id == 32 then avatar.grabbed = id end
                else
                    local eye, direction, view = ply:EyePos(), ply:GetAimVector(), ply:EyeAngles()
                    if not remoteGrab then
                        local distance = math.min(eye:Distance(trace.HitPos), 720)
                        for id, body in pairs(bodies) do
                            if body.propKey and not body.animated and IsValid(body.entity) then
                                local offset = body.target - eye
                                local along = offset:Dot(direction)
                                local radius = math.Clamp(body.entity:BoundingRadius(), 12, 64)
                                if along > 8 and along < distance and offset:LengthSqr() - along*along < radius*radius then
                                    distance = along
                                    remoteGrab = {id=id, distance=along, angles=body.angle, view=view, offset=body.target-(eye+direction*along)}
                                end
                            end
                        end
                    end
                    local held = remoteGrab and bodies[remoteGrab.id]
                    if held then
                        if reloadPressed then remoteGrab.unfreezeUntil=now+.3 end
                        local target = eye + direction * remoteGrab.distance + remoteGrab.offset
                        if ply:KeyDown(IN_USE) then
                            remoteGrab.angles = Angle(
                                math.NormalizeAngle(remoteGrab.angles.p + math.AngleDifference(view.p,remoteGrab.view.p)),
                                math.NormalizeAngle(remoteGrab.angles.y + math.AngleDifference(view.y,remoteGrab.view.y)),remoteGrab.angles.r)
                        end
                        remoteGrab.view = view
                        local a = remoteGrab.angles
                        local unfreeze=remoteGrab.unfreezeUntil and now<remoteGrab.unfreezeUntil or false
                        request.grab = {entityId=remoteGrab.id, position=triple(unfreeze and held.target or target), angles={x=a.p,y=a.y,z=a.r},
                            freeze=not unfreeze and ply:KeyDown(IN_ATTACK2),unfreeze=unfreeze}
                        avatar.beam = triple(held.target)
                        avatar.grabbed = held.propKey
                    end
                end
            end
        end
        if not request.grab then remoteGrab = nil end
        localGrabRequest=request.grab
        avatar.playback = math.Clamp(ply:GetPlaybackRate(),0,8)
        avatar.dead, avatar.respawn = not ply:Alive(), ply:KeyDown(IN_ATTACK) or ply:KeyDown(IN_JUMP)
        local shot = ply:GetNW2Int("GLinkShotId",0)
        if shot > initialShot then avatar.shot = {id=shot, ["end"]=triple(ply:GetNW2Vector("GLinkShotEnd")),
            start=triple(ply:GetNW2Vector("GLinkShotStart")),surface=ply:GetNW2Bool("GLinkShotSurface")} end
        if avatar.dead then
            local rag = ply:GetRagdollEntity()
            if IsValid(rag) then
                avatar.bones=bonePose(rag,24)
                if avatar.bones then
                    avatar.ragdoll=true
                    local a=rag:GetAngles()
                    avatar.position,avatar.angles=triple(rag:GetPos()),{x=a.p,y=a.y,z=a.r}
                end
            end
        end
        while sounds[1] and now-sounds[1].at > .5 do table.remove(sounds,1) end
        if #sounds>0 then avatar.sounds=sounds end
        if now >= offerAt and GLinkUI and GLinkUI.content then
            request.workshop = GLinkUI.content.Offers()
            offerAt = now+3
        end
        request.avatar, request.entities = avatar, entities(now)
        if sharedNpcHost and next(pendingNpcs) then
            local offers = {}
            for id,npc in pairs(pendingNpcs) do
                if npc.expires<now then pendingNpcs[id]=nil
                else offers[#offers+1]={id=id,class=npc.class,position=npc.position} end
            end
            request.npcs=offers
        end
        local cycle=avatar.cycle
        request.sequence,avatar.cycle=nil,nil
        local signature=util.TableToJSON(request)
        if signature==previousInput and now<fullAt then return end
        previousInput,fullAt=signature,now+.5
        request.sequence,avatar.cycle=sequence,cycle
        local encoded = util.TableToJSON({sessionId = active, time = os.time(), input = request})
        if encoded then file.Write("glink/bridge/world-input.json", encoded) end
    end

    local function remove(body)
        if IsValid(body.weapon) then body.weapon:Remove() end
        if IsValid(body.entity) then body.entity:Remove() end
    end

    local function available(path)
        return modelPath(path) and (file.Exists(path,"GAME") or util.IsValidModel(path)) and path:lower() ~= "models/error.mdl"
    end

    local function createReplica(model,ragdoll)
        if not available(model) then return end
        util.PrecacheModel(model)
        local entity
        if ragdoll then entity=ClientsideRagdoll(model,RENDERGROUP_OPAQUE)
        else entity=ClientsideModel(model,RENDERGROUP_OPAQUE) end
        if not IsValid(entity) then return end
        if (entity:GetModel() or ""):lower()=="models/error.mdl" or ragdoll and entity:GetPhysicsObjectCount()==0 then
            entity:Remove(); return
        end
        return entity
    end

    local stockPlayer = "models/player/kleiner.mdl"
    local retryModels = {}
    local function applyBody(row, model, seen, playerModel, pose, now)
        local target, angle = Vector(row.x, row.y, row.z), Angle(0, row.yaw, 0)
        local ragdoll = false
        local requested
        if pose then
            local p, a = pose.position, pose.angles
            ragdoll = pose.ragdoll == true and type(pose.bones)=="table" and #pose.bones>0
            target, angle = Vector(p.x,p.y,p.z), Angle(playerModel and not ragdoll and 0 or a.x,a.y,playerModel and not ragdoll and 0 or a.z)
            requested=pose.model
            if available(requested) and (retryModels[requested] or 0)<=now then model=requested
            else
                missing[requested]=true
                if not playerModel then return end
                ragdoll=false
            end
        end
        local body = bodies[row.id]
        if not body or not IsValid(body.entity) or body.model~=model or body.ragdoll~=ragdoll then
            local entity=createReplica(model,ragdoll)
            if not IsValid(entity) and requested then
                retryModels[requested]=now+1
                missing[requested]=true
                if playerModel then
                    model,ragdoll=stockPlayer,false
                    if body and IsValid(body.entity) and body.model==model and not body.ragdoll then
                        entity=body.entity
                    else entity=createReplica(model,false) or createReplica("models/player/group01/male_07.mdl",false) end
                end
            end
            if not IsValid(entity) then return end
            if not body or entity~=body.entity then
                if body then remove(body) end
                body={entity=entity,animated=playerModel and not ragdoll,model=model,ragdoll=ragdoll,samples={}}
                if ragdoll then
                    body.parts={}
                    local rootPos,rootAngle=entity:GetPos(),entity:GetAngles()
                    for index=0,math.min(entity:GetPhysicsObjectCount(),64)-1 do
                        local phys=entity:GetPhysicsObjectNum(index)
                        local renderBone=entity:TranslatePhysBoneToBone(index)
                        if IsValid(phys) and renderBone and renderBone>=0 then
                            local localPos,localAngle=WorldToLocal(phys:GetPos(),phys:GetAngles(),rootPos,rootAngle)
                            body.parts[entity:GetBoneName(renderBone)]={phys=phys,position=localPos,angle=localAngle}
                            phys:EnableMotion(false)
                            phys:EnableCollisions(false)
                        end
                    end
                else
                    entity:SetPos(target)
                    entity:SetAngles(angle)
                end
                if playerModel then
                    entity.GetPlayerColor=function()
                        local c=body.color
                        return c and Vector(c.x,c.y,c.z) or Vector(1,1,1)
                    end
                end
            end
            bodies[row.id] = body
        end
        if requested==body.model then missing[requested]=nil end
        if pose then
            local ent = body.entity
            body.color=pose.color
            if body.checkedMaterials ~= model then
                body.checkedMaterials=model
                for _,mat in ipairs(ent:GetMaterials()) do
                    if Material(mat):IsError() then missing["materials/"..mat..".vmt"]=true end
                end
            end
            if requested==body.model then
                ent:SetSkin(math.Clamp(pose.skin or 0,0,math.max(0,ent:SkinCount()-1)))
                for i, group in ipairs(pose.groups or {}) do
                    if i<=ent:GetNumBodyGroups() then ent:SetBodygroup(i-1,math.Clamp(group,0,math.max(0,ent:GetBodygroupCount(i-1)-1))) end
                end
            end
            if playerModel and not body.ragdoll then
                ent:SetPoseParameter("aim_pitch", pose.pitch or 0)
                local v = Vector(pose.velocity.x,pose.velocity.y,0)
                local moving = v:LengthSqr() > 16
                local direction = moving and math.AngleDifference(v:Angle().y,angle.y) or 0
                ent:SetPoseParameter("move_yaw",direction)
                ent:SetPoseParameter("move_x",moving and math.cos(math.rad(direction)) or 0)
                ent:SetPoseParameter("move_y",moving and -math.sin(math.rad(direction)) or 0)
                local name = requested==body.model and (pose.animation or ""):lower() or ""
                local seq = ent:LookupSequence(name)
                if seq < 0 or name:find("reference",1,true) or name == "ragdoll" or name == "a_proportions" or
                    pose.airborne and not name:find("jump",1,true) or pose.crouching and not name:find("crouch",1,true) or
                    moving and name:find("idle",1,true) then
                    local act = pose.airborne and "JUMP" or pose.crouching and (moving and "WALK_CROUCH" or "IDLE_CROUCH") or moving and "RUN" or "IDLE"
                    local base = "ACT_HL2MP_" .. act
                    local activity = _G[base .. "_" .. (pose.hold or "normal"):upper()] or _G[base]
                    seq = activity and ent:SelectWeightedSequence(activity) or -1
                    if seq < 0 then
                        local candidates = pose.airborne and {"jump_holding_jump","jump_slam"} or
                            pose.crouching and {"cidle_all","cwalk_all"} or moving and {"run_all_01","walk_all"} or {"idle_all_01","idle_subtle"}
                        for _, candidate in ipairs(candidates) do
                            seq=ent:LookupSequence(candidate)
                            if seq>=0 then break end
                        end
                    end
                end
                if seq >= 0 and seq ~= body.sequence then
                    ent:ResetSequence(seq)
                    ent:SetCycle(pose.cycle or 0)
                    body.sequence=seq
                end
                local rate=pose.playback or 1
                ent:SetPlaybackRate(moving and rate<.01 and 1 or rate)
                body.beam, body.tint, body.grabbed = pose.beam, pose.tint, pose.grabbed
                local last = played[row.id] or 0
                for _, cue in ipairs(pose.sounds or {}) do
                    if cue.id > last then
                        last=cue.id
                        if file.Exists("sound/"..cue.path,"GAME") then
                            sound.Play(cue.path,Vector(cue.position.x,cue.position.y,cue.position.z),75,cue.pitch,cue.volume)
                        else missing["sound/"..cue.path]=true end
                    end
                end
                played[row.id]=last
                if body.weaponModel ~= pose.weapon or body.weaponClass ~= pose.weaponClass or
                    pose.weapon and not IsValid(body.weapon) and now >= (body.retryWeaponAt or 0) then
                    body.retryWeaponAt=now+2
                    if IsValid(body.weapon) then body.weapon:Remove() end
                    body.weaponModel, body.weaponClass = pose.weapon, pose.weaponClass
                    if pose.weapon and not available(pose.weapon) then missing[pose.weapon]=true end
                    if available(pose.weapon) then
                        body.weapon = ClientsideModel(pose.weapon, RENDERGROUP_OPAQUE)
                        if IsValid(body.weapon) then
                            body.weapon:SetParent(ent)
                            if pose.weaponClass == "weapon_physgun" then
                                -- The stock weapon-color proxy only reads owners of type Player.
                                body.weapon.RenderOverride = function(weaponEntity)
                                    local t=body.tint
                                    if not t then weaponEntity:DrawModel(); return end
                                    local r,g,b=render.GetColorModulation()
                                    render.SetColorModulation(.4+.6*t.x,.4+.6*t.y,.4+.6*t.z)
                                    weaponEntity:DrawModel()
                                    render.SetColorModulation(r,g,b)
                                end
                            end
                            body.weapon:AddEffects(EF_BONEMERGE)
                        end
                    end
                end
                if IsValid(body.weapon) then
                    body.weapon:SetSkin(pose.weaponClass == "weapon_physgun" and 1 or pose.weaponSkin or 0)
                    body.weapon:SetNoDraw(pose.dead == true)
                end
            end
        elseif playerModel and body.moving ~= row.moving then
            body.moving = row.moving
            local animation = body.entity:LookupSequence(row.moving and "run_all_01" or "idle_all_01")
            if animation >= 0 then body.entity:ResetSequence(animation) end
        end
        local previous = body.samples or {}
        if body.target and body.target:DistToSqr(target) > 256*256 then previous = {} end
        local bones
        if body.ragdoll then
            bones={}
            for _,bone in ipairs(pose.bones or {}) do
                if bone.name and body.parts[bone.name] then
                    local p,a=bone.position,bone.angles
                    bones[bone.name]={position=Vector(p.x,p.y,p.z),angle=Angle(a.x,a.y,a.z)}
                end
            end
        end
        previous[#previous+1] = {time=now,pos=target,ang=angle,bones=bones}
        if #previous > 6 then table.remove(previous,1) end
        body.samples, body.target, body.angle = previous, target, angle
        body.propKey = not playerModel and pose and pose.key or nil
        seen[row.id] = true
    end

    local function applyCombatEffects(events)
        if lastEffect==nil then
            lastEffect=events[#events] and events[#events].id or 0
            return
        end
        for _,event in ipairs(events) do
            if event.id>lastEffect then
                lastEffect=event.id
                local position=Vector(event.position.x,event.position.y,event.position.z)
                local normal=Vector(event.normal.x,event.normal.y,event.normal.z)
                local data=EffectData()
                data:SetOrigin(position)
                data:SetNormal(normal)
                if event.kind=="impact" then
                    if event.source~=active then
                        util.Effect("AR2Impact",data)
                        util.Decal("Impact.Concrete",position+normal*3,position-normal*7)
                    end
                else
                    util.Effect("BloodImpact",data)
                    local cue=event.kind=="death" and "vo/npc/male01/no02.wav" or "vo/npc/male01/pain07.wav"
                    sound.Play(cue,position,72,100,.8)
                end
            end
        end
    end

    local function consume(now)
        local data = Storage.read("bridge/world")
        local frame = type(data) == "table" and data.sessionId == active and data.snapshot or nil
        if not frame or frame.tick <= lastTick or frame.sequence < firstSequence then return end
        lastTick, lastSnapshot = frame.tick, now
        applyCombatEffects(frame.effects or {})
        sampleCount = sampleCount + 1
        if now - measureStart >= 1 then
            measuredHz = sampleCount / (now - measureStart)
            measureStart, sampleCount = now, 0
        end
        if pendingAction and frame.actionId == actionId then pendingAction = nil end
        local seen, targets, lifeAction, health = {}, {}, 0, 100
        for _, player in ipairs(frame.players or {}) do
            if player.id == active then
                if player.health == 0 and LocalPlayer():Alive() then lifeAction=1
                elseif lastLife and (player.life or 0)>lastLife and not LocalPlayer():Alive() then lifeAction=2 end
                lastLife,health = player.life or 0,player.health or 100
                World.target = Vector(player.x, player.y, player.z)
                if not own then
                    own = World.target
                    hook.Run("GLinkWorldReady")
                end
            else
                applyBody(player, "models/player/kleiner.mdl", seen, true, player.avatar, now)
                if player.health ~= 0 and player.avatar and not player.avatar.dead then targets[#targets+1]=player end
            end
        end
        for _, prop in ipairs(frame.props or {}) do
            applyBody(prop, "models/props_junk/wood_crate001a.mdl", seen, false, nil, now)
        end
        for _, prop in ipairs(frame.entities or {}) do
            if prop.owner ~= active then
                applyBody({id=prop.entityId,x=0,y=0,z=0,yaw=0}, nil, seen, false, prop, now)
            end
        end
        for _, npc in ipairs(frame.npcs or {}) do
            if pendingNpcs[npc.id] then
                pendingNpcs[npc.id]=nil
                net.Start("GLink.SharedNpc"); net.WriteString(npc.id); net.SendToServer()
            end
            local model=npcModels[npc.class]
            if model and npc.activity~="dead" then
                local p=npc.position
                applyBody({id=npc.id,x=p.x,y=p.y,z=p.z,yaw=npc.yaw},model,seen,false,nil,now)
                local body=bodies[npc.id]
                if body and body.npcActivity~=npc.activity then
                    body.npcActivity=npc.activity
                    local act=npc.activity=="run" and ACT_RUN or npc.activity=="attack" and ACT_MELEE_ATTACK1 or ACT_IDLE
                    local sequence=act and body.entity:SelectWeightedSequence(act) or -1
                    if sequence>=0 then body.entity:ResetSequence(sequence) end
                    body.animated=true
                end
            end
        end
        local drives = {}
        predictedGrab=nil
        for _, drive in ipairs(frame.drives or {}) do
            if drive.owner == active and drive.controller ~= active then drives[#drives+1] = drive end
            if drive.controller==active and not drive.target.freeze and not drive.target.unfreeze then predictedGrab=drive.target end
        end
        if #drives > 0 or World.driving then
            World.driving = #drives > 0
            net.Start("GLink.PropDrive")
            net.WriteUInt(#drives,3)
            for _, drive in ipairs(drives) do
                local p,a = drive.target.position,drive.target.angles
                net.WriteString(drive.key)
                net.WriteVector(Vector(p.x,p.y,p.z))
                net.WriteAngle(Angle(a.x,a.y,a.z))
                net.WriteBool(drive.target.freeze == true)
                net.WriteUInt(drive.authority or 0,31)
            end
            net.SendToServer()
        end
        if lifeAction ~= 0 or lastHealth~=health or now>=nextNative then
            lastHealth=health
            nextNative=now+.25
            net.Start("GLink.NativeWorld"); net.WriteBool(true); net.WriteUInt(lifeAction,2); net.WriteUInt(health,7); net.WriteUInt(#targets,6)
            for _, t in ipairs(targets) do net.WriteString(t.id); net.WriteVector(Vector(t.x,t.y,t.z+36)) end
            net.WriteBool(sharedNpcHost)
            net.SendToServer()
        end
        for id, body in pairs(bodies) do
            if not seen[id] then
                remove(body)
                bodies[id] = nil
            end
        end
    end

    local nextFrame = 0
    hook.Add("Think", "GLink.WorldClient", function()
        if not active then return end
        local now = SysTime()
        if lastThink and now - lastThink > 1 then lastSnapshot = now end
        lastThink = now
        if not session.Connected() then
            World.Exit()
            hook.Run("GLinkWorldLost", "The shared world stopped responding.")
            return
        end
        sample(now)
        if now >= nextFrame then
            nextFrame = now + .045
            consume(now)
        end
        if now - lastSnapshot > 12 then
            if own then clear(); own = nil end
            return
        end
        local dt = RealFrameTime()
        local fraction = math.Clamp(dt * 18, 0, 1)
        if own then own = LerpVector(fraction, own, World.target) end
        for id, body in pairs(bodies) do
            if IsValid(body.entity) then
                local samples=body.samples
                local renderTime = now - math.Clamp(1.25/math.max(measuredHz,10),.06,.18)
                while #samples>2 and samples[2].time<=renderTime do table.remove(samples,1) end
                local a,b=samples[1],samples[2] or samples[1]
                local blend=math.Clamp((renderTime-a.time)/math.max(.001,b.time-a.time),0,1)
                local pos,ang=LerpVector(blend,a.pos,b.pos),LerpAngle(blend,a.ang,b.ang)
                if predictedGrab and predictedGrab.entityId==id and localGrabRequest and localGrabRequest.entityId==id then
                    local approved=predictedGrab.position
                    local requested=localGrabRequest.position
                    local wanted=Vector(requested.x,requested.y,requested.z)
                    if wanted:DistToSqr(Vector(approved.x,approved.y,approved.z))<72*72 and wanted:DistToSqr(pos)<96*96 then
                        local angles=localGrabRequest.angles
                        pos=LerpVector(.75,pos,wanted)
                        ang=LerpAngle(.75,ang,Angle(angles.x,angles.y,angles.z))
                    end
                end
                if body.ragdoll then
                    for name,part in pairs(body.parts) do
                        local p=(a.bones or {})[name] or part
                        local q=(b.bones or {})[name] or p
                        if IsValid(part.phys) then
                            local physPos,physAng=LocalToWorld(LerpVector(blend,p.position,q.position),
                                LerpAngle(blend,p.angle,q.angle),pos,ang)
                            part.phys:SetPos(physPos,true)
                            part.phys:SetAngles(physAng)
                        end
                    end
                    body.entity:SetNoDraw(false)
                else
                    body.entity:SetPos(pos)
                    body.entity:SetAngles(ang)
                end
                if body.animated then body.entity:FrameAdvance(dt) end
            end
        end
    end)

    function World.Missing()
        for path in pairs(missing) do
            if not modelPath(path) and file.Exists(path,"GAME") then missing[path]=nil end
        end
        return missing
    end
    local beamMaterial=Material("sprites/physbeam")
    hook.Add("PostDrawTranslucentRenderables","GLink.RemotePhysgun",function(_,sky)
        if not active or sky then return end
        for _,body in pairs(bodies) do
            if body.beam and IsValid(body.weapon) then
                local muzzle=body.weapon:GetAttachment(1)
                local t=body.tint or {x=.3,y=.7,z=1}
                local tip=Vector(body.beam.x,body.beam.y,body.beam.z)
                if body.grabbed then
                    for _,prop in pairs(bodies) do
                        if prop.propKey==body.grabbed and IsValid(prop.entity) then tip=prop.entity:WorldSpaceCenter(); break end
                    end
                end
                render.SetMaterial(beamMaterial)
                render.DrawBeam(muzzle and muzzle.Pos or body.weapon:GetPos(),tip,3,0,1,Color(t.x*255,t.y*255,t.z*255))
            end
        end
    end)
    concommand.Add("glink_status", function()
        local state = session.State()
        local info = state and state.status
        print("GarryLink | " .. (session.Connected() and "Connected" or "Disconnected") .. " | map " .. game.GetMap())
        if not info then return end
        print(info.name, state.sessionId, #info.players .. "/" .. info.maxPlayers, (state.pingMs or "?") .. " ms")
        print("World", active and own and "synchronized" or "waiting", "remote entities", table.Count(bodies))
        print(string.format("Snapshot rate %.1f Hz | frame time %.2f ms", measuredHz, RealFrameTime()*1000))
        for _, player in ipairs(info.players) do print("Participant", player.nickname, player.participantId or "") end
    end)

    hook.Add("HUDPaint", "GLink.WorldHud", function()
        if not active then return end
        local caption = own and "GLink   •   Q-menu props" or "Loading shared world…"
        draw.SimpleTextOutlined(caption, "GL.Text", 16, 16, color_white, TEXT_ALIGN_LEFT, TEXT_ALIGN_TOP, 1, color_black)
    end)

    hook.Add("ShutDown", "GLink.WorldCleanup", World.Exit)
    return World
end

-- Inspect the entire content-only archive before mounting the exact inspected bytes.
local function u32(data,p)
    local a,b,c,d=data:byte(p,p+3)
    if not d then error("Truncated archive.") end
    return a+b*256+c*65536+d*16777216
end
local kinds={models={mdl=true,vvd=true,vtx=true,phy=true,ani=true},materials={vmt=true,vtf=true},
    sound={wav=true,mp3=true},maps={bsp=true}}
local function passiveMap(bytes)
    if #bytes<1036 or bytes:sub(1,4)~="VBSP" then return false end
    local version=u32(bytes,5)
    if version<19 or version>21 or u32(bytes,13+40*16)~=0 or u32(bytes,13+57*16)~=0 then return false end
    local offset,length=u32(bytes,9),u32(bytes,13)
    if offset<1036 or length==0 or length>8*1024*1024 or offset+length>#bytes then return false end
    local lump=bytes:sub(offset+1,offset+length):gsub("%z+$","")
    local classes={worldspawn=true,info_player_start=true,info_player_deathmatch=true,info_player_teamspawn=true,
        light=true,light_spot=true,light_environment=true,env_fog_controller=true,sky_camera=true,
        env_cubemap=true,info_node=true,info_node_air=true,prop_static=true,prop_physics=true,func_detail=true}
    local keys={classname=true,origin=true,angles=true,model=true,skin=true,body=true,hammerid=true,
        targetname=true,spawnflags=true,skyname=true,maxpropscreenwidth=true,world_mins=true,world_maxs=true,
        detailmaterial=true,detailvbsp=true,mapversion=true,comment=true,sounds=true,startdark=true,
        coldworld=true,chaptertitle=true,occludermincollide=true,minoccluderarea=true,maxoccludeearea=true,
        minpropscreenwidth=true,prop_screen_fade=true,_light=true,_ambient=true,_lighthdr=true,
        _lighthdrscale=true,pitch=true,rendercolor=true,rendermode=true,renderamt=true}
    local cursor=1
    local function space()
        local _,stop=lump:find("^%s*",cursor)
        cursor=stop+1
    end
    local function quoted()
        space()
        local _,stop,value=lump:find('^"([^"%c]*)"',cursor)
        if not stop or value:find("\\",1,true) then return nil end
        cursor=stop+1
        return value
    end
    local hasWorld=false
    while true do
        space()
        if cursor>#lump then return hasWorld end
        if lump:sub(cursor,cursor)~="{" then return false end
        cursor=cursor+1
        local class
        while true do
            space()
            if lump:sub(cursor,cursor)=="}" then cursor=cursor+1; break end
            local key,value=quoted(),quoted()
            if not key or not value or not keys[key:lower()] then return false end
            if key:lower()=="classname" then
                if class then return false end
                class=value:lower()
            end
        end
        if not classes[class] then return false end
        hasWorld=hasWorld or class=="worldspawn"
    end
end

local function validate(data, required, mapHash)
    local p,rows,seen=22,{},{}
    if #data>128*1024*1024 or data:sub(1,5)~="GMAD"..string.char(3) then error("Unsupported Workshop archive.") end
    local function z(limit)
        local stop=data:find(string.char(0),p,true)
        if not stop or stop-p>limit then error("Invalid archive header.") end
        local value=data:sub(p,stop-1); p=stop+1; return value
    end
    if z(0)~="" then error("External archive dependencies are unsupported.") end
    z(256); z(65536); z(256); p=p+4
    while true do
        local n=u32(data,p); p=p+4
        if n==0 then break end
        if n~=#rows+1 or n>4096 then error("Invalid file index.") end
        local name=z(180)
        local folder,ext=name:match("^([a-z]+)/"),name:match("%.([a-z0-9]+)$")
        if not kinds[folder] or not kinds[folder][ext] or not name:match("^[a-z0-9_./ %-]+$") or seen[name] or
            name:find("..",1,true) or name:find("//",1,true) or name:find("/.",1,true) or name:find("[%. ]/") then
            error("Archive contains code, an unsafe path or unsupported content.")
        end
        for segment in name:gmatch("[^/]+") do
            local stem=segment:match("^[^.]+")
            if stem=="con" or stem=="aux" or stem=="nul" or stem=="prn" or stem:match("^com%d$") or stem:match("^lpt%d$") then error("Reserved file name.") end
        end
        local size,high,crc=u32(data,p),u32(data,p+4),u32(data,p+8); p=p+12
        if high~=0 or size<1 or size>#data then error("Invalid file size.") end
        rows[n]={name=name,size=size,crc=crc}; seen[name]=true
    end
    if #rows==0 then error("Empty content archive.") end
    for _,row in ipairs(rows) do
        local bytes=data:sub(p,p+row.size-1); p=p+row.size
        if #bytes~=row.size or tonumber(util.CRC(bytes))~=row.crc then error("File checksum mismatch.") end
        if row.name==required and mapHash and util.SHA256(bytes):lower()~=mapHash:lower() then
            error("The archive's BSP differs from the host map checksum.")
        end
        if file.Exists(row.name,"GAME") then
            if file.Size(row.name,"GAME")~=row.size or util.SHA256(file.Read(row.name,"GAME") or "")~=util.SHA256(bytes) then
                error("Content would replace an existing file: "..row.name)
            end
        end
        if row.name:match("%.bsp$") and not passiveMap(bytes) then
            error("Map contains unsupported packages, entities or executable map logic.")
        end
    end
    if p+3~=#data or tonumber(util.CRC(data:sub(1,p-1)))~=u32(data,p) then error("Archive checksum mismatch.") end
    return seen
end

return function(UI,C)
    local Content, mounted={},{}
    function Content.Offers()
        if not UI.settings.clientAddons then return nil end
        local rows,map={},game.GetMap()
        for _,a in ipairs(engine.GetAddons()) do
            local id=tostring(a.wsid or "")
            if a.mounted and id:match("^[1-9]%d*$") and #id<=20 then
                local title=(a.title or id):gsub("%c"," "):sub(1,80)
                rows[#rows+1]={id=id,title=title~="" and title or id,map=file.Exists("maps/"..map..".bsp",a.title or id) and map or nil}
            end
        end
        table.sort(rows,function(a,b) if (a.map~=nil)~=(b.map~=nil) then return a.map~=nil end; return a.id<b.id end)
        while #rows>32 do table.remove(rows) end
        return #rows>0 and rows or nil
    end
    local function available()
        local ids=table.Copy(mounted)
        for _,a in ipairs(engine.GetAddons()) do if a.mounted then ids[tostring(a.wsid)]=true end end
        local state=UI.session.State()
        local missing={}
        local host=state and state.status and state.status.content
        if host and not mounted[host.sha256] then
            missing[#missing+1]={id=host.sha256,title="Host content pack",map=host.map,bytes=host.bytes,
                host=true,mapHash=state.status.map and state.status.map.sha256}
        end
        for _,offer in ipairs(state and state.status and state.status.workshop or {}) do
            if not ids[offer.id] then missing[#missing+1]=offer end
        end
        return missing
    end
    local pending
    local function mount(item,bytes,required)
        if type(bytes)~="string" then error("The downloaded archive could not be read.") end
        local digest=util.SHA256(bytes):lower()
        if item.host and (#bytes~=item.bytes or digest~=item.id:lower()) then error("Host archive checksum mismatch.") end
        local files=validate(bytes,required,item.mapHash)
        if required and not files[required] then error("The archive does not contain the required map.") end
        file.CreateDir("glink/content")
        local cache="glink/content/"..digest..".dat"
        if not file.Write(cache,bytes) or file.Read(cache,"DATA") ~= bytes then error("Verified bytes could not be cached.") end
        if not game.MountGMA("data/"..cache) then error("GMod could not mount the verified content.") end
        mounted[item.id]=true
    end
    local function download(item,done,required)
        if not UI.settings.clientAddons or pending then done(false,"Content downloads are disabled or busy."); return end
        local identity=UI.session.State() and UI.session.State().sessionId
        local ticket={}
        pending=ticket
        local function finish(bytes,problem)
            if pending~=ticket then return end
            timer.Remove("GLink.WorkshopTimeout")
            pending=nil
            if not identity or not UI.session.State() or UI.session.State().sessionId~=identity then done(false,"The requesting session ended."); return end
            if problem then done(false,problem); return end
            local ok,result=pcall(mount,item,bytes,required)
            done(ok,ok and ("Mounted "..item.title) or tostring(result))
        end
        if item.host then
            local path="glink/bridge/content-"..item.id:lower()..".dat"
            if not UI.session.DownloadContent(item.id,function(ok,state)
                local bytes=ok and file.Size(path,"DATA")==item.bytes and file.Read(path,"DATA") or nil
                if file.Exists(path,"DATA") then file.Delete(path) end
                finish(bytes, not ok and state.error or nil)
            end) then finish(nil,"Could not start the host download.") end
            return
        end
        timer.Create("GLink.WorkshopTimeout",120,1,function()
            if pending==ticket then pending=nil; done(false,"Workshop download timed out.") end
        end)
        if not UI.session.ApproveWorkshop(item.id,function(ok,state)
            if pending~=ticket then return end
            if not ok then finish(nil,state.error or "Workshop content was not authorized."); return end
            steamworks.DownloadUGC(item.id,function(_,handle)
                if pending~=ticket then return end
                if not handle or handle:Size()>128*1024*1024 then finish(nil,"Download unavailable or over 128 MiB."); return end
                handle:Seek(0)
                finish(handle:Read(handle:Size()))
            end)
        end) then finish(nil,"Could not request Windows approval."); end
    end

    local resolving
    local function plan(root,done)
        if root.host then done({root}); return end
        if resolving or pending then done(nil,"Another content request is in progress."); return end
        local ticket={}
        resolving=ticket
        local installed=table.Copy(mounted)
        for _,addon in ipairs(engine.GetAddons()) do
            if addon.mounted then installed[tostring(addon.wsid)]=true end
        end
        local ordered, status, count = {}, {}, 0
        local function finish(ok,problem)
            if resolving~=ticket then return end
            resolving=nil
            timer.Remove("GLink.DependencyResolution")
            done(ok and ordered or nil,problem)
        end
        timer.Create("GLink.DependencyResolution",30,1,function() finish(false,"Steam Workshop dependency lookup timed out.") end)
        local visit
        visit=function(id,depth,complete)
            if resolving~=ticket then return end
            if status[id]=="done" then complete(); return end
            if status[id]=="visiting" then finish(false,"Workshop dependency cycle detected."); return end
            count=count+1
            if depth>8 or count>32 then finish(false,"Workshop dependency graph is too large."); return end
            status[id]="visiting"
            steamworks.FileInfo(id,function(meta)
                if resolving~=ticket then return end
                if type(meta)~="table" or meta.error or meta.banned or type(meta.children)~="table" then
                    finish(false,"Could not verify Workshop dependencies for "..id.."."); return
                end
                local children={}
                for _,child in ipairs(meta.children) do
                    local childId=type(child)=="number" and child<=9007199254740991 and string.format("%.0f",child) or child
                    if type(childId)~="string" or #childId>20 or not childId:match("^[1-9]%d*$") then
                        finish(false,"Invalid Workshop dependency ID."); return
                    end
                    children[#children+1]=childId
                    if #children>32 then finish(false,"Workshop dependency graph is too large."); return end
                end
                local nextChild=1
                local function advance()
                    local child=children[nextChild]
                    if child then nextChild=nextChild+1; visit(child,depth+1,advance); return end
                    status[id]="done"
                    if not installed[id] then
                        local title=type(meta.title)=="string" and meta.title:gsub("%c"," "):sub(1,80) or id
                        ordered[#ordered+1]=id==root.id and root or {id=id,title=title}
                    end
                    complete()
                end
                advance()
            end)
        end
        visit(root.id,0,function() finish(true) end)
    end

    local function approve(item,done,required)
        plan(item,function(items,problem)
            if not items then done(false,problem); return end
            if #items==0 then done(false,"The offered Workshop pack is already mounted."); return end
            local frame=C.window("Approve content",525,365,true)
            local settled=false
            frame.OnRemove=function() if not settled then done(false,"Download cancelled.") end end
            local scroll=C.scroll(frame); scroll:Dock(FILL)
            local parent=scroll:GetCanvas()
            C.label(parent,item.host and "Download from the authenticated host?" or "Download these items from Steam Workshop?")
            C.actions(parent,{{"Approve downloads",function()
                settled=true
                frame:Close()
                local index=1
                local function nextItem(ok,message)
                    if not ok then done(false,message); return end
                    local entry=items[index]
                    if not entry then done(true,"Required content mounted."); return end
                    index=index+1
                    download(entry,nextItem,entry.id==item.id and required or nil)
                end
                nextItem(true)
            end,160},{"Cancel",function() frame:Close() end}})
            for _,entry in ipairs(items) do
                C.label(parent,entry.host and entry.title or (entry.title.." ("..entry.id..")"))
            end
        end)
    end
    function Content.Review()
        local frame=C.window("Review required content",540,390,true)
        local sc=C.scroll(frame); sc:Dock(FILL)
        local parent=sc:GetCanvas()
        local rows=available()
        for path in pairs(UI.world.Missing()) do C.label(parent,"Missing asset: "..path) end
        if #rows==0 then C.label(parent,"No missing packs were offered by this session.") end
        for _,item in ipairs(rows) do
            C.label(parent,item.host and (item.title.."  ("..math.ceil(item.bytes/1024).." KiB)") or (item.title.."  ("..item.id..")"))
            C.actions(parent,{{"Download and mount",function()
                approve(item,function(_,message) C.dialog("AddonShare",message) end)
            end,165}})
        end
    end
    function Content.Map(map,done)
        for _,item in ipairs(available()) do
            if item.map==map and UI.settings.clientAddons then
                approve(item,done,"maps/"..map..".bsp")
                return
            end
        end
        done(false,"Map "..map.." is missing and the session offered no matching content.")
    end
    return Content
end

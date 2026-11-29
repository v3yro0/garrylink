"""Exercise production GLua through the map approval and Workshop callback."""
import hashlib
from pathlib import Path
import struct
import sys
import zlib
from lupa.lua51 import LuaRuntime

lua = LuaRuntime(encoding=None)
lua.globals()[b"sha"] = lambda data: hashlib.sha256(data).hexdigest().encode()
lua.globals()[b"crc"] = lambda data: str(zlib.crc32(data)).encode()
lua.execute(b"""
timer={Create=function()end,Remove=function()end}
util={SHA256=sha,CRC=crc}
local storage={}
local mounted,callback,approve,result
file={Exists=function(k) return storage[k]~=nil end,CreateDir=function() end,
    Write=function(k,v) storage[k]=v; return true end,Read=function(k) return storage[k] end,
    Size=function(k)return storage[k] and #storage[k] or -1 end,Delete=function(k)storage[k]=nil end}
table.Copy=function(x) local r={};for k,v in pairs(x) do r[k]=v end;return r end
engine={GetAddons=function() return {} end}
game={MountGMA=function(path) assert(storage[path:sub(6)]==payload); mounted=true; return true end}
local graph={}
local order={}
local allowNative=true
local function consent(_,complete)complete(allowNative,{error="denied"});return true end
steamworks={DownloadUGC=function(id,fn) order[#order+1]=id;callback=fn end,
    FileInfo=function(id,fn)fn({title=id,children=graph[id] or {}}) end}
local function controls()
    return {window=function() return {Close=function(self) self:OnRemove() end} end,
        scroll=function()return {Dock=function()end,GetCanvas=function()return {}end}end,
        label=function() end,actions=function(_,rows) approve=rows[1][2] end}
end
function exercise(data)
    payload=data; mounted=false; callback=nil; result=nil; storage={};graph={}
    local UI={settings={clientAddons=true},session={ApproveWorkshop=consent,State=function()return {sessionId="test",status={
        workshop={{id="123",title="Workshop test",map="gm_demo"}}}}end}}
    local content=dofile("lua/glink/content.lua")(UI,controls())
    content.Map("gm_demo",function(ok,why) result=ok end)
    assert(not callback and not mounted)
    approve()
    if callback then callback("untrusted-path",{Size=function() return #data end,Seek=function() end,Read=function() return data end}) end
    return result and mounted or false
end
function exerciseHost(data,mapHash,changed)
    payload=data; mounted=false; callback=nil; result=nil; storage={}
    local id=sha(data)
    local state={sessionId="test",status={content={sha256=id,bytes=#data,map="gm_demo"},map={sha256=mapHash}}}
    local UI={settings={clientAddons=true},session={State=function() return state end,
        DownloadContent=function(digest,complete)
            assert(digest==id and not mounted)
            local path="glink/bridge/content-"..id..".dat"
            storage[path]=changed and ("X"..data:sub(2)) or data
            complete(true,state)
            assert(storage[path]==nil)
            return true
        end}}
    local content=dofile("lua/glink/content.lua")(UI,controls())
    content.Map("gm_demo",function(ok) result=ok end)
    assert(not mounted)
    approve()
    return result and mounted or false
end
function exerciseDependencies(data,dep,cycle)
    storage={};callback=nil;approve=nil;result=nil;order={}
    graph={["123"]={"124","125"},["124"]={"125"},["125"]=cycle and {"123"} or {}}
    local UI={settings={clientAddons=true},session={ApproveWorkshop=consent,State=function()return {sessionId="test",status={
        workshop={{id="123",title="Root",map="gm_demo"}}}}end}}
    dofile("lua/glink/content.lua")(UI,controls()).Map("gm_demo",function(ok)result=ok end)
    assert(not callback and #order==0)
    if cycle then return not approve and result==false end
    approve()
    local function complete(bytes)
        payload=bytes
        callback("",{Size=function()return #bytes end,Seek=function()end,Read=function()return bytes end})
    end
    complete(dep);complete(dep);complete(data)
    return result and table.concat(order,",")=="125,124,123"
end
function deniedWorkshop(data)
    allowNative=false
    local result=exercise(data)
    allowNative=true
    return not result and not callback and not mounted
end
""")
def pack(files):
    head = b"GMAD"+bytes([3])+bytes(16)+bytes(1)+b"content"+bytes(1)+bytes(2)+struct.pack("<I",1)
    table = bytearray()
    body = bytearray()
    for i,(path,data) in enumerate(files,1):
        table.extend(struct.pack("<I",i)+path+bytes(1)+struct.pack("<QI",len(data),zlib.crc32(data)))
        body.extend(data)
    block=head+table+bytes(4)+body
    return block+struct.pack("<I",zlib.crc32(block))

bsp=bytearray(1036)
bsp[:4]=b"VBSP"
entities=b'{"classname" "worldspawn"}'
struct.pack_into("<III",bsp,4,20,len(bsp),len(entities))
bsp.extend(entities)
base=[(b"maps/gm_demo.bsp",bytes(bsp))]
ok=lua.globals()[b"exercise"]
assert ok(pack(base))
assert lua.globals()[b"deniedWorkshop"](pack(base))
for path in (b"lua/autorun/test.lua",b"bin/test.dll",b"materials/../test.vmt",b"models//name.mdl",b"maps/gm_demo.bsp"):
    assert not ok(pack(base+[(path,b"test")]))
assert not ok(pack(base)[:-1]+b"X")
assert not ok(pack([(b"maps/gm_demo.bsp",bytes(bsp).replace(b"worldspawn",b"lua_run   "))]))
assert not ok(pack([(b"models/example.mdl",b"model")]))
print("PASS map approval, verified content-only mount, path checks, duplicate rejection, file integrity, script and binary rejection, map identity")
host=lua.globals()[b"exerciseHost"]
assert host(pack(base),hashlib.sha256(bsp).hexdigest().encode(),False)
assert not host(pack(base),b"0"*64,False)
assert not host(pack(base),hashlib.sha256(bsp).hexdigest().encode(),True)
print("PASS approved host content mount, BSP mismatch rejection and archive hash recheck")
graph=lua.globals()[b"exerciseDependencies"]
dependency=pack([(b"models/test.mdl",b"fixture")])
assert graph(pack(base),dependency,False)
assert graph(pack(base),dependency,True)
print("PASS recursive Workshop order, shared dependency deduplication, approval gating and cycle rejection")
if len(sys.argv) == 2:
    archive = Path(sys.argv[1])
    exported_map = archive.parent / "export/maps/gm_demo.bsp"
    assert host(archive.read_bytes(), hashlib.sha256(exported_map.read_bytes()).hexdigest().encode(), False)
    print("PASS loose-file GMA generated by the server passed the production client checks")

-- Run from the repository root with Lua 5.1. VGUI controls and mailbox I/O are test doubles.
local callbacks, fields, buttons, requests, confirmation = {}, {}, {}, {}, nil
local seq = 0
function SysTime() seq = seq + .26; return seq end
function LocalPlayer() return {} end
function IsValid() return false end
string.Trim = function(s) return s:match("^%s*(.-)%s*$") end
table.Copy = function(t) local out = {}; for k,v in pairs(t) do out[k] = v end; return out end
hook = {Add = function(_, name, fn) callbacks[name] = fn end}
file = {Exists = function() return false end}
util = {SHA256 = function() return string.format("%064x", math.floor(SysTime()*100)) end}
local storage = dofile("lua/glink/storage.lua")
local bridge = {lease=string.rep("a",64), time=os.time(), state={}, tlsPolicy=2,worldPolicy=2,securityPolicy=1}
storage.read = function(name) if name == "bridge/state" then return bridge end end
storage.write = function(name, value)
    assert(name == "bridge/request")
    table.insert(requests, table.Copy(value))
    return true
end
include = function(path) if path == "glink/storage.lua" then return storage end; return {} end
local session = dofile("lua/glink/session.lua")
local ui = {pages={}, session=session, settings={reconnect=true}, Log=function() end}
ui.Show = function(page) ui.page = page end
local C = {theme={}, heading=function() end, label=function() return {} end}
C.entry = function(_, name, value)
    local f = {value=tostring(value or "")}
    function f:GetValue() return self.value end
    function f:SetText(v) self.value = v end
    fields[name] = f
    return f
end
C.actions = function(_, actions)
    for _, a in ipairs(actions) do buttons[a[1]] = a[2] end
    return {}
end
C.dialog = function(title, message, fn) confirmation = {title, message, fn} end
dofile("lua/glink/screens/servers.lua")(ui,C,storage,function() end)
local peer = string.rep("AB",32)
local manual = string.rep("cd:",31) .. "cd"
local function response(state)
    state.id = requests[#requests].id
    bridge.state = state
    callbacks["GLink.BridgeSession"]()
end
local function form(preset)
    ui.direct = preset
    confirmation = nil
    ui.pages["Direct IP"]({})
end
form({address="192.168.100.16", port=27020})
fields["Advanced: optional certificate SHA-256"]:SetText(manual)
buttons["Test Connection"]()
assert(requests[1].pin == string.rep("CD",32) and requests[1].host == "192.168.100.16")
response({phase="error", stage="certificate", canReview=true, presentedPin=peer, expectedPin=requests[1].pin})
assert(confirmation[1] == "Server certificate changed" and #requests == 1)
confirmation[3]()
assert(requests[2].retryOf == requests[1].id and requests[2].pin == peer and requests[2].port == 27020)
response({phase="tested", challenge={name="Test"}, pingMs=5})
assert(ui.sessionStage == "tested")
form({address="192.168.100.16", port=27020})
buttons["Connect"]()
assert(requests[3].pin == "" and requests[3].action == "begin")
response({phase="error", stage="certificate", canReview=true, presentedPin=peer})
assert(confirmation[1] == "Trust this LAN host?" and #requests == 3)
local listing = {address="example.test", port=27020, listingId=string.rep("1",64), origin="https://directory.test/"}
form(listing)
buttons["Test Connection"]()
assert(requests[4].origin == listing.origin and requests[4].listingId == listing.listingId and requests[4].pin == "")
response({phase="error", stage="certificate", canReview=false, presentedPin=peer})
assert(confirmation == nil and ui.page == "ConnectionError")
form(listing)
fields["IP address or hostname"]:SetText("different.test")
buttons["Test Connection"]()
assert(#requests == 4 and confirmation[1] == "Directory endpoint changed")
confirmation[3]()
assert(#requests == 4 and ui.direct.address == "different.test" and ui.direct.origin == nil)
form({address="127.0.0.1", port=27020})
ui.LocalHostPin = function() return peer end
buttons["Test Connection"]()
assert(requests[5].localIdentity and requests[5].pin == peer and requests[5].host == "127.0.0.1")
response({phase="tested", challenge={name="Local"}, pingMs=1})
bridge.tlsPolicy = nil
buttons["Test Connection"]()
assert(#requests == 5 and ui.sessionError:find("older GLink Bridge",1,true))
print("PASS Direct Connect GLua normalization, LAN consent and retry, local pin, directory binding, no public fallback, and outdated Bridge detection")

local answer, row, list
local listingRow = {id=listing.listingId, server={host=listing.address, port=27020, name="Public test",
    description="", players=0, maxPlayers=8, password=true, protocol=1}}
include = function(path)
    assert(path == "glink/discovery.lua")
    return {Request=function(_, mode, opts, done)
        assert(mode == "internet" and opts.directory == listing.origin and opts.pin == "")
        answer = done
        return true
    end}
end
local directorySettings = {url=listing.origin,pin=""}
storage.read = function(name) if name == "directory" then return directorySettings end end
storage.write = function(name) assert(name == "directory" or name == "servers"); return true end
ui.saved = {}
function IsValid(control) return control ~= nil end
C.actions = function(_, actions)
    local controls = {}
    for i,a in ipairs(actions) do buttons[a[1]] = a[2]; controls[i] = {SetEnabled=function() end} end
    return controls
end
C.label = function() return {SetText=function() end} end
C.check = function() return {GetChecked=function() return false end} end
C.list = function() list = {Clear=function() row=nil end}; return list end
C.line = function(_, entry) row = {GLData=entry} end
dofile("lua/glink/screens/discovery.lua")(ui,C,storage)
ui.pages.Internet({})
buttons["Refresh"]()
answer({listings={listingRow}})
list:OnRowSelected(nil,row)
buttons["Direct Connect"]()
assert(ui.direct.listingId == listingRow.id and ui.direct.origin == listing.origin and ui.direct.pin == nil)
buttons["Save server"]()
assert(#ui.saved == 1 and ui.saved[1].listingId == listingRow.id and ui.saved[1].origin == listing.origin)
ui.direct = nil
ui.OpenSavedListing(ui.saved[1])
answer({listings={listingRow}})
assert(ui.direct.listingId == listingRow.id and ui.direct.address == listingRow.server.host)
print("PASS Internet browser refresh, Directory to Direct Connect handoff and authenticated saved listing reopen")

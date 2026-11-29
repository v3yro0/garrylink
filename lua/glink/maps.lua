local Maps = {}


function Maps.Valid(name)
    return type(name) == "string" and #name <= 64 and name:match("^[A-Za-z0-9_%-]+$") ~= nil
end

function Maps.Installed(name)
    return Maps.Valid(name) and file.Exists("maps/" .. name .. ".bsp", "GAME")
end

function Maps.Choices()
    local choices, seen = {}, {}
    local function add(name)
        if not Maps.Valid(name) or seen[name] then return end
        seen[name] = true
        choices[#choices + 1] = name
    end
    add(game.GetMap())
    for _, bsp in ipairs(file.Find("maps/*.bsp", "GAME")) do add(bsp:sub(1, -5)) end
    table.sort(choices)
    return choices
end

return Maps

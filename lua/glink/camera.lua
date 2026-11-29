local Camera = {}
local position, view, playerView
local speed = 280
local sensitivity = GetConVar("sensitivity")

function Camera.Available()
    return game.SinglePlayer() and IsValid(LocalPlayer())
end

function Camera.Active()
    return position ~= nil
end

function Camera.Toggle()
    if Camera.Active() then
        position, view, playerView = nil, nil, nil
        return false
    end
    if not Camera.Available() then return nil end
    local player = LocalPlayer()
    position = player:EyePos()
    playerView = player:EyeAngles()
    view = Angle(playerView.p, playerView.y, 0)
    return true
end

hook.Add("CalcView", "GLink.DevelopmentCamera", function(_, _, _, fov)
    if not Camera.Active() or not Camera.Available() then return end
    return {origin = position, angles = view, fov = fov, drawviewer = true}
end)

hook.Add("CreateMove", "GLink.FreezeLocalCameraPlayer", function(command)
    if not Camera.Active() or not Camera.Available() then return end
    command:ClearMovement()
    command:ClearButtons()
    command:SetViewAngles(playerView)
end)

hook.Add("InputMouseApply", "GLink.DevelopmentCameraMouse", function(_, x, y)
    if not Camera.Active() or not Camera.Available() then return end
    if not vgui.CursorVisible() and not gui.IsGameUIVisible() then
        local scale = .022 * (sensitivity and sensitivity:GetFloat() or 3)
        view.y = math.NormalizeAngle(view.y - x * scale)
        view.p = math.Clamp(view.p + y * scale, -89, 89)
    end
    return true
end)

local function down(key)
    return input.IsKeyDown(key) and 1 or 0
end

hook.Add("Think", "GLink.DevelopmentCameraMove", function()
    if not Camera.Active() then return end
    if not Camera.Available() then Camera.Toggle(); return end
    if vgui.CursorVisible() or gui.IsGameUIVisible() then return end
    local direction = view:Forward() * (down(KEY_W) - down(KEY_S)) +
        view:Right() * (down(KEY_D) - down(KEY_A)) +
        Vector(0, 0, down(KEY_SPACE) - down(KEY_LCONTROL))
    local multiplier = input.IsKeyDown(KEY_LSHIFT) and 3 or 1
    position = position + direction:GetNormalized() * (speed * multiplier * math.min(RealFrameTime(), .05))
end)

hook.Add("PlayerBindPress", "GLink.DevelopmentCameraSpeed", function(_, bind, pressed)
    if not pressed or not Camera.Active() or not Camera.Available() then return end
    if bind == "invnext" then speed = math.min(2400, speed * 1.2)
    elseif bind == "invprev" then speed = math.max(50, speed / 1.2)
    else return end
    return true
end)

hook.Add("HUDPaint", "GLink.DevelopmentCameraOverlay", function()
    if not Camera.Active() or not Camera.Available() then return end
    local player = LocalPlayer():GetPos()
    draw.SimpleTextOutlined(string.format("GLink camera | Local player %.0f, %.0f, %.0f | Speed %.0f",
        player.x, player.y, player.z, speed), "GL.Text", 16, 16, color_white,
        TEXT_ALIGN_LEFT, TEXT_ALIGN_TOP, 1, color_black)
end)

return Camera

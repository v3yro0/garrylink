local Theme = {
    ink = Color(32, 57, 76), muted = Color(64, 82, 97),
    border = Color(143, 170, 189), focus = Color(31, 100, 163),
    success = Color(64, 158, 57), error = Color(188, 77, 67), warning = Color(167, 116, 38),
    glass = Color(185, 213, 233, 199), paper = Color(239, 247, 251, 220)
}
local palettes = {
    ["Aero Blue"] = {{185, 213, 233}, {239, 247, 251}},
    ["Aero Silver"] = {{202, 209, 216}, {243, 246, 249}},
    ["Classic 2008"] = {{184, 196, 171}, {237, 241, 227}},
    ["Midnight"] = {{113, 149, 185}, {226, 238, 250}}
}
local shade = Material("vgui/gradient-d", "smooth")
Theme.logo = Material("glink/logo.png", "smooth")

surface.CreateFont("GL.Title", {font = "Segoe UI", size = 25, weight = 400})
surface.CreateFont("GL.Text", {font = "Segoe UI", size = 14, weight = 500})
surface.CreateFont("GL.Small", {font = "Segoe UI", size = 13, weight = 500})

function Theme.apply(settings)
    local palette = palettes[settings.theme] or palettes["Aero Blue"]
    Theme.glass = Color(palette[1][1], palette[1][2], palette[1][3], math.floor(settings.opacity * 255 / 100 + .5))
    Theme.paper = Color(palette[2][1], palette[2][2], palette[2][3], 220)
end

function Theme.rect(w, h, color, x, y)
    surface.SetDrawColor(color)
    surface.DrawRect(x or 0, y or 0, w, h)
end

function Theme.borderRect(w, h, color)
    surface.SetDrawColor(color or Theme.border)
    surface.DrawOutlinedRect(0, 0, w, h)
end

function Theme.gradient(w, h, top, bottom)
    Theme.rect(w, h, top)
    surface.SetMaterial(shade)
    surface.SetDrawColor(bottom)
    surface.DrawTexturedRect(0, 0, w, h)
end

return Theme

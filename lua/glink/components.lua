local Theme = include("glink/theme.lua")
local C = {theme = Theme}

local function controlPaint(self, w, h)
    local top, bottom = Color(242, 250, 255, 245), Color(152, 195, 223, 165)
    if not self:IsEnabled() then
        top, bottom = Color(233, 238, 242), Color(194, 204, 212)
    elseif self.Depressed or self.GLSelected then
        top, bottom = Color(147, 191, 223), Color(231, 246, 255, 150)
    elseif self:IsHovered() then
        top, bottom = Color(248, 253, 255), Color(116, 184, 228, 190)
    elseif self.GLPrimary then
        top, bottom = Color(238, 250, 234), Color(141, 191, 130, 180)
    end
    Theme.gradient(w, h, top, bottom)
    Theme.borderRect(w, h, self:HasFocus() and Theme.focus or Theme.border)
end

function C.label(parent, value, font, color)
    local label = vgui.Create("DLabel", parent)
    label:SetFont(font or "GL.Text")
    label:SetTextColor(color or Theme.ink)
    label:SetText(value or "")
    label:SetWrap(true)
    label:SetAutoStretchVertical(true)
    label:Dock(TOP)
    label:DockMargin(0, 0, 0, 6)
    return label
end

function C.heading(parent, title, subtitle)
    C.label(parent, title, "GL.Title")
    if subtitle then C.label(parent, subtitle, "GL.Small", Theme.muted) end
end

function C.button(parent, title, action, width, primary)
    local control = vgui.Create("DButton", parent)
    control:SetText(title)
    control:SetFont("GL.Text")
    control:SetTextColor(action and Theme.ink or Theme.muted)
    control:SetSize(width or 120, 29)
    control:SetEnabled(action ~= nil)
    control.GLPrimary = primary
    control.Paint = controlPaint
    if action then control.DoClick = action end
    return control
end

function C.row(parent, height)
    local panel = vgui.Create("DPanel", parent)
    panel:Dock(TOP)
    panel:SetTall(height or 34)
    panel:DockMargin(0, 0, 0, 5)
    panel:SetPaintBackground(false)
    return panel
end

function C.actions(parent, items)
    local panel = C.row(parent)
    local buttons = {}
    for i, item in ipairs(items) do
        buttons[i] = C.button(panel, item[1], item[2], item[3], item[4])
    end
    panel.PerformLayout = function(self, w)
        local x, y = 0, 0
        for i, button in ipairs(buttons) do
            local width = math.min(items[i][3] or 120, math.max(1, w))
            if x > 0 and x + width > w then x, y = 0, y + 34 end
            button:SetPos(x, y)
            button:SetWide(width)
            x = x + width + 5
        end
        if self:GetTall() ~= y + 34 then self:SetTall(y + 34) end
    end
    return buttons
end

function C.panel(parent, height)
    local panel = C.row(parent, height)
    panel:DockPadding(8, 8, 8, 6)
    panel.Paint = function(_, w, h)
        Theme.rect(w, h, Theme.paper)
        Theme.borderRect(w, h)
    end
    return panel
end

function C.entry(parent, title, value, mode)
    C.label(parent, title, "GL.Small")
    local entry = vgui.Create("DTextEntry", parent)
    entry:SetName(title)
    entry:Dock(TOP)
    entry:SetTall(28)
    entry:DockMargin(0, 0, 0, 8)
    entry:SetFont("GL.Text")
    entry:SetText(tostring(value or ""))
    entry:SetTextColor(Theme.ink)
    if mode == "numeric" then entry:SetNumeric(true) end
    if mode == "password" then
        entry:SetTextHidden(true)
        entry:SetHistoryEnabled(false)
    end
    entry.Paint = function(self, w, h)
        Theme.rect(w, h, Theme.paper)
        Theme.borderRect(w, h, self:HasFocus() and Theme.focus or Theme.border)
        self:DrawTextEntryText(Theme.ink, Color(135, 190, 230), Theme.ink)
    end
    return entry
end

function C.check(parent, title, value, action, style)
    local control = vgui.Create("DCheckBoxLabel", parent)
    control:Dock(TOP)
    control:SetTall(23)
    control:DockMargin(0, 1, 0, 5)
    control:SetText(title)
    control:SetFont("GL.Text")
    control:SetTextColor(Theme.ink)
    control:SetValue(value and 1 or 0)
    local box = control.Button
    box.Paint = function(self, w, h)
        if style == "radio" then
            draw.SimpleText(self:GetChecked() and "◉" or "○", "GL.Text", w / 2, h / 2,
                self:IsHovered() and Theme.focus or Theme.ink, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
            return
        end
        controlPaint(self, w, h)
        if style == "toggle" then
            Theme.rect(6, 7, self:GetChecked() and Theme.success or Theme.muted, self:GetChecked() and w - 7 or 1, 4)
        elseif self:GetChecked() then
            draw.SimpleText("✓", "GL.Text", w / 2, h / 2, Theme.ink, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
        end
    end
    control.OnChange = function(_, checked) if action then action(checked) end end
    return control
end

function C.dropdown(parent, title, options, selected, action)
    C.label(parent, title, "GL.Small")
    -- Keep options in the same modal input hierarchy and scroll canvas as the button.
    local row = C.row(parent, 28)
    local list
    local function close() if IsValid(list) then list:Remove() end; row:SetTall(28) end
    local dropdown
    dropdown = C.button(row, "", function()
        if IsValid(list) then close(); return end
        local height = math.min(#options, 6) * 27
        if height == 0 then return end
        list = C.scroll(row)
        list:Dock(FILL)
        list:SetZPos(1)
        row:SetTall(28 + height)
        for _, option in ipairs(options) do
            local choice = C.button(list:GetCanvas(), option, function()
                close()
                dropdown:SetValue(option)
                action(option)
            end)
            choice:Dock(TOP)
            choice:SetTall(27)
        end
    end)
    dropdown:SetZPos(0)
    dropdown:Dock(TOP)
    dropdown:SetTall(28)
    dropdown.SetValue = function(self, value) self:SetText(value .. "  ▾") end
    dropdown:SetValue(selected)
    return dropdown
end

function C.slider(parent, title, min, max, value, action)
    local slider = vgui.Create("DNumSlider", parent)
    slider:Dock(TOP)
    slider:SetTall(30)
    slider:DockMargin(0, 0, 0, 6)
    slider:SetText(title)
    slider.Label:SetFont("GL.Text")
    slider.Label:SetTextColor(Theme.ink)
    slider.TextArea:SetTextColor(Theme.ink)
    slider:SetMinMax(min, max)
    slider:SetDecimals(0)
    slider:SetValue(value)
    slider.OnValueChanged = function(_, nextValue) action(math.floor(nextValue + .5)) end
    return slider
end

function C.scroll(parent)
    local scroll = vgui.Create("DScrollPanel", parent)
    local bar = scroll:GetVBar()
    bar.Paint = function(_, w, h) Theme.rect(w, h, Theme.glass) end
    for _, part in ipairs({bar.btnUp, bar.btnDown, bar.btnGrip}) do part.Paint = controlPaint end
    return scroll
end

function C.image(parent, size)
    local image = vgui.Create("DImage", parent)
    image:SetMaterial(Theme.logo)
    image:SetSize(size, size)
    return image
end

function C.logo(parent, size, action)
    if not action then return C.image(parent, size) end
    local logo = C.button(parent, "", action, size)
    logo:SetTall(size)
    logo.Paint = function(self, w, h)
        surface.SetMaterial(Theme.logo)
        surface.SetDrawColor(255, 255, 255)
        surface.DrawTexturedRect(0, 0, w, h)
        if self:HasFocus() then Theme.borderRect(w, h, Theme.focus) end
    end
    return logo
end

function C.window(title, width, height, modal)
    local frame = vgui.Create("DFrame")
    frame:SetName(title)
    frame:SetSize(math.min(width, ScrW() - 20), math.min(height, ScrH() - 20))
    frame:SetMinWidth(math.min(width, 490, ScrW() - 20))
    frame:SetMinHeight(math.min(height, 360, ScrH() - 20))
    frame:Center()
    frame:SetTitle("")
    frame:ShowCloseButton(false)
    frame:SetDraggable(true)
    frame:SetSizable(not modal)
    frame:SetScreenLock(true)
    frame:DockPadding(10, 39, 10, 9)
    frame.Paint = function(_, w, h)
        Theme.rect(w, h, Theme.glass)
        Theme.borderRect(w, h)
        Theme.gradient(w - 2, 30, Color(234, 247, 255, 200), Color(139, 184, 217, 190))
        draw.SimpleText(title, "GL.Text", 32, 15, Theme.ink, TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER)
    end
    local icon = C.image(frame, 20)
    icon:SetPos(6, 5)
    local close = C.button(frame, "×", function() frame:Close() end, 27)
    close:SetTall(24)
    local max, min
    if not modal then
        max = C.button(frame, "□", function()
            if frame.GLRestore then
                frame:SetSize(unpack(frame.GLRestore))
                frame.GLRestore = nil
            else
                frame.GLRestore = {frame:GetSize()}
                frame:SetSize(ScrW() - 20, ScrH() - 20)
            end
            frame:Center()
        end, 27)
        min = C.button(frame, "–", function() frame:SetVisible(false) end, 27)
        max:SetTall(24)
        min:SetTall(24)
    end
    local baseLayout = frame.PerformLayout
    frame.PerformLayout = function(self, w, h)
        baseLayout(self, w, h)
        close:SetPos(w - 31, 3)
        if max then max:SetPos(w - 60, 3) end
        if min then min:SetPos(w - 89, 3) end
    end
    frame:MakePopup()
    if modal then frame:DoModal() end
    return frame
end

function C.dialog(title, message, confirm, kind, tall)
    local frame = C.window(title, tall and 580 or 460, tall or 195, true)
    C.label(frame, message, nil, kind == "error" and Theme.error or kind == "warning" and Theme.warning or Theme.ink)
    C.actions(frame, {
        {confirm and "Confirm" or "OK", function()
            frame:Close()
            if confirm then confirm() end
        end, 100, true},
        confirm and {"Cancel", function() frame:Close() end, 85} or nil
    })
end

function C.list(parent, columns, height)
    local list = vgui.Create("DListView", parent)
    list:Dock(TOP)
    list:SetTall(height or 230)
    list:DockMargin(0, 0, 0, 8)
    list:SetMultiSelect(false)
    list:SetDataHeight(23)
    list.Paint = function(_, w, h)
        Theme.rect(w, h, Theme.paper)
        Theme.borderRect(w, h)
    end
    for _, title in ipairs(columns) do
        local column = list:AddColumn(title)
        column.Header:SetFont("GL.Text")
        column.Header:SetTextColor(Theme.ink)
        column.Header.Paint = controlPaint
    end
    return list
end

function C.line(list, data, ...)
    local line = list:AddLine(...)
    line.GLData = data
    line.Paint = function(self, w, h)
        if self:IsLineSelected() then
            Theme.rect(w, h, Color(145, 197, 231, 215))
        elseif self:IsHovered() then
            Theme.rect(w, h, Color(181, 215, 237, 180))
        elseif self:GetAltLine() then
            Theme.rect(w, h, Color(225, 239, 248, 130))
        end
    end
    for _, column in ipairs(line.Columns) do
        column:SetFont("GL.Text")
        column:SetTextColor(Theme.ink)
    end
    return line
end

function C.progress(parent)
    local progress = vgui.Create("DProgress", parent)
    progress:Dock(TOP)
    progress:SetTall(18)
    progress:DockMargin(0, 0, 0, 6)
    progress.Paint = function(self, w, h)
        Theme.rect(w, h, Theme.paper)
        Theme.rect((w - 2) * self:GetFraction(), h - 2, Theme.success, 1, 1)
        Theme.borderRect(w, h)
    end
    return progress
end

return C

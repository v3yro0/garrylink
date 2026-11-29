return function(UI, C, Storage)
    UI.pages.Lab = function(parent)
        local theme, settings = C.theme, table.Copy(UI.settings)
        local events = {}
        local eventText, progress, radio
        local function record(message)
            events[#events + 1] = os.date("%H:%M:%S") .. "  " .. message
            if #events > 25 then table.remove(events, 1) end
            if IsValid(eventText) then eventText:SetText(table.concat(events, "\n")) end
        end

        C.heading(parent, "Component Test Lab", "Development fixtures. Server rows and connection states are simulated.")
        C.actions(parent, {
            {"Test button", function() record("PASS — standard button responded") end, 110},
            {"Primary button", function() record("PASS — primary button responded") end, 115, true},
            {"Disabled button", nil, 118}
        })
        C.check(parent, "Test switch", false, function(value) record("Switch: " .. tostring(value)) end, "toggle")
        C.check(parent, "Test checkbox", false, function(value) record("Checkbox: " .. tostring(value)) end)
        radio = {}
        local function choose(index, checked)
            if checked then
                radio[3 - index].Button:SetChecked(false)
                record("Radio selected: " .. index)
            elseif not radio[3 - index]:GetChecked() then
                radio[index].Button:SetChecked(true)
            end
        end
        radio[1] = C.check(parent, "Radio A", true, function(value) choose(1, value) end, "radio")
        radio[2] = C.check(parent, "Radio B", false, function(value) choose(2, value) end, "radio")
        local entry = C.entry(parent, "Text input", "Example")
        entry.OnEnter = function(self) record("Text submitted: " .. self:GetValue():sub(1, 80)) end
        local number = C.entry(parent, "Numeric input", 27020, "numeric")
        number.OnEnter = function(self) record("Number submitted: " .. self:GetValue():sub(1, 25)) end
        C.entry(parent, "Password masking fixture", "", "password")
        C.dropdown(parent, "Test dropdown", {"One", "Two", "Three"}, "One", function(value) record("Dropdown: " .. value) end)
        C.slider(parent, "Test slider", 0, 100, 50, function(value) record("Slider: " .. value) end)

        C.heading(parent, "Glass and palette")
        C.slider(parent, "Glass opacity", 25, 100, settings.opacity, function(value)
            settings.opacity = value
            theme.apply(settings)
        end)
        C.dropdown(parent, "Theme preview", Storage.themes, settings.theme, function(value)
            settings.theme = value
            theme.apply(settings)
            record("Theme: " .. value)
        end)
        UI.body.OnRemove = function() theme.apply(UI.settings) end
        local swatches = C.row(parent, 40)
        local colors = {{theme.glass, "Glass"}, {theme.paper, "Content"}, {theme.border, "Border"}, {theme.ink, "Text"},
            {theme.success, "Success"}, {theme.error, "Error"}, {theme.warning, "Warning"}}
        swatches.Paint = function(_, w)
            local width = w / #colors
            for i, item in ipairs(colors) do
                local x = (i - 1) * width
                local color = i == 1 and theme.glass or i == 2 and theme.paper or item[1]
                theme.rect(width - 2, 15, color, x, 0)
                draw.SimpleText(item[2], "GL.Small", x + 2, 18, theme.ink)
            end
        end

        C.heading(parent, "Logo")
        local strip = C.row(parent, 74)
        for _, size in ipairs({16, 24, 32, 48}) do
            local image = C.image(strip, size)
            image:Dock(LEFT)
            image:DockMargin(0, 0, 5, 74 - size)
        end
        local logo = C.logo(strip, 70, function() record("PASS — logo click responded") end)
        logo:SetPos(150, 0)
        C.slider(parent, "Logo size", 18, 72, 70, function(value) logo:SetSize(value, value) end)

        C.heading(parent, "Dialogs and progress")
        C.actions(parent, {
            {"Information", function() C.dialog("Information fixture", "The information dialog opened."); record("Information opened") end, 105},
            {"Warning", function() C.dialog("Warning fixture", "Example warning.", nil, "warning"); record("Warning opened") end, 92},
            {"Error", function() C.dialog("Error fixture", "Example error.", nil, "error"); record("Error opened") end, 92},
            {"Confirmation", function()
                C.dialog("Confirmation fixture", "Record a confirmation?", function() record("PASS — confirmation accepted") end)
            end, 108}
        })
        progress = C.progress(parent)
        C.actions(parent, {{"Test progress", function()
            local started = SysTime()
            progress.Think = function(self)
                local fraction = math.min(1, (SysTime() - started) / 2)
                self:SetFraction(fraction)
                if fraction == 1 then
                    self.Think = nil
                    record("PASS — progress reached 100%")
                end
            end
        end, 125}})
        C.label(parent, "● Connected (fixture)", nil, theme.success)
        C.label(parent, "● Connecting (fixture)", nil, theme.warning)
        C.label(parent, "● Disconnected (fixture)", nil, theme.error)

        C.heading(parent, "Browser fixture")
        local search = C.entry(parent, "Search fixture rows", "")
        local list = C.list(parent, {"Simulated server", "Map", "Players"}, 107)
        local info = C.label(parent, "Select a fixture.")
        local fixtures = {{"GLink Sandbox EU", "gm_construct", "3/16"}, {"Physics Laboratory", "gm_flatgrass", "2/8"},
            {"Vanilla 2008", "gm_construct", "0/8"}}
        local function refresh()
            list:Clear()
            info:SetText("Select a fixture.")
            for _, fixture in ipairs(fixtures) do
                if (fixture[1] .. " " .. fixture[2]):lower():find(search:GetValue():lower(), 1, true) then
                    C.line(list, fixture, unpack(fixture))
                end
            end
        end
        list.OnRowSelected = function(_, _, line)
            local fixture = line.GLData
            info:SetText(table.concat(fixture, " | ") .. " | Simulated")
            record("PASS — fixture selection updated")
        end
        search.OnChange = function() refresh(); record("Search results: " .. #list:GetLines()) end
        refresh()

        C.heading(parent, "Component results and events")
        eventText = C.entry(parent, "Event log", "")
        eventText:SetMultiline(true)
        eventText:SetEditable(false)
        eventText:SetTall(130)
        C.actions(parent, {{"Reset controls", function() UI.Show("Lab") end, 124}})
        record("Lab ready.")
    end
end

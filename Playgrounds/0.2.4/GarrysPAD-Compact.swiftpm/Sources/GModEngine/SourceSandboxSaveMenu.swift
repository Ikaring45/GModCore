import GModLua

extension GMLuaRuntime {
    /// Use the registered Sandbox tab and its existing icon/order. The
    /// embedded browser cannot host the desktop Workshop JavaScript bridge.
    /// Do no file IO at startup, and reuse a fixed number of Derma controls.
    public func installLocalSandboxSavePanel() throws {
        guard realm == .client else { return }
        try execute(Self.savePanelSource, sourceName: "=(Local Sandbox saves)")
    }

    private static let savePanelSource = #"""
    if not spawnmenu or not spawnmenu.GetCreationTabs then return end
    local tab = spawnmenu.GetCreationTabs()["#spawnmenu.category.saves"]
    if not tab then return end
    local function phrase(key, fallback)
        local text = language.GetPhrase(key)
        if not text or text == key then return fallback end
        return text
    end
    tab.Function = function()
        local panel = vgui.Create("DPanel")
        panel:DockPadding(8,8,8,8)
        local map = game.GetMap()
        local function button(parent, dock, label)
            local b = vgui.Create("DButton", parent)
            b:Dock(dock)
            b:DockMargin(2,2,2,2)
            b:SetText(label)
            b:SetTall(38)
            return b
        end
        local save = button(panel, TOP, phrase("saves.savegame", "Save game") .. "   " .. map)
        save:SetIcon("icon16/disk.png")
        local nav = vgui.Create("DPanel", panel)
        nav:Dock(BOTTOM)
        nav:SetTall(42)
        local prev = button(nav, LEFT, "<")
        local nextPage = button(nav, RIGHT, ">")
        local pageText = vgui.Create("DLabel", nav)
        pageText:Dock(FILL)
        pageText:SetContentAlignment(5)
        pageText:SetDark(true)
        local scroll = vgui.Create("DScrollPanel", panel)
        scroll:Dock(FILL)
        local rows, entries = {}, {}
        local page, count = 1, 8
        local loadText = phrase("saves.dialog_load", "Load")
        for i=1,count do
            local row = button(scroll:GetCanvas(), TOP, "")
            row:SetVisible(false)
            row.DoClick = function(self)
                if self.SavePath then RunConsoleCommand("gm_load", self.SavePath) end
            end
            rows[i] = row
        end
        local function show(n)
            local pages = math.max(1, math.ceil(#entries / count))
            page = math.Clamp(n, 1, pages)
            prev:SetEnabled(page > 1)
            nextPage:SetEnabled(page < pages)
            pageText:SetText(#entries == 0 and phrase("saves.none", "No local saves") or (page .. " / " .. pages))
            for i,row in ipairs(rows) do
                local name = entries[(page-1)*count+i]
                row:SetVisible(name ~= nil)
                row.SavePath = nil
                if name then
                    local base = name:sub(1,-5)
                    local info = "saves/" .. base .. ".txt"
                    local size = file.Size(info,"GAME") or -1
                    local title = size > 0 and size <= 4096 and file.Read(info,"GAME") or base
                    local sameMap = title:sub(1,#map+1) == map .. " "
                    if sameMap then row.SavePath = "saves/" .. name end
                    row:SetEnabled(sameMap)
                    row:SetText((sameMap and loadText .. "    " or "") .. title)
                end
            end
            scroll:InvalidateLayout(true)
        end
        local function refresh()
            entries = file.Find("saves/*.gms","MOD","datedesc") or {}
            show(1)
        end
        save.DoClick = function() RunConsoleCommand("gm_save") end
        prev.DoClick = function() show(page-1) end
        nextPage.DoClick = function() show(page+1) end
        local paint = panel.Paint
        panel.Paint = function(self,w,h)
            self.Paint = paint
            refresh()
            if paint then return paint(self,w,h) end
        end
        hook.Add("PostGameSaved", "SandboxLocalSaveList", function()
            if IsValid(panel) then refresh() end
        end)
        return panel
    end
    """#
}

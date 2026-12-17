--[[
gr_button.lua: the small floating Gambits button, the twin of the small Squads button: a small themed button on the screen that opens (and closes) the Gambits
window. Drag it anywhere; it settles on the screen edges and on the other small buttons (Squads, Ask) so they end up side by side, never on top of each other, stays
on the screen and remembers where it was left. It hides while the window is open, unless "Keep it while this window is open" is on, and Options > Gambits button (or
/gambit button on|off) turns it off.

  Bt = require('gr_button').new({
      settings = function() -> { button, button_stay, btn_x, btn_y }, save = function(),
      theme = function() -> theme table, scale = function() -> 1.0 = 100 %,
      is_open = function() -> bool, toggle = function(),
      now = os.clock, layout = <xk_layout instance>|nil, Float = <xk_float>, Snap = <xk_ui_snap>,
  })
  Bt.draw(imgui)    every frame (the caller catches an error and reports it)
  Bt.shown(imgui)   would the button be drawn now
  Bt.state          { rect = {x, y, w, h} of the last drawn frame }

Every style push has its pop: the pushes are counted as they succeed and taken back after the window, whether it drew or failed.
]]

local B = { VERSION = 1, WIN = 'Gambits##GambitsRevampedButton', ID = 'Gambits##gr_open', KEY = 'gr_button' }
B.DEFAULT = { 102, 240 }    -- the first place: right of the small Squads button (18, 240, 76 wide)
B.SIZE = { 84, 30 }

local function flag(name) return rawget(_G, name) or 0 end

function B.new(env)
    local O = { state = { rect = { x = 0, y = 0, w = 0, h = 0 } } }
    local Float, Snap = env.Float, env.Snap
    local fl
    local open = { true }
    local token = { colors = 0, vars = 0 }
    local SIZE = { 0, 0 }
    local screenRect, screenAt = { x = 0, y = 0, w = 1920, h = 1080 }, -100

    local function now() return env.now() end
    local function sc(n) return math.floor(n * ((env.scale and env.scale()) or 1) + 0.5) end

    function O.shown()
        local st = env.settings()
        if st.button == false then return false end
        if env.is_open() and st.button_stay ~= true then return false end
        return true
    end

    local function make(g)
        if fl or not (Float and Snap) then return end
        local lay = env.layout
        fl = Float.new({
            key = B.KEY, snap = Snap, now = now, avoid = true, default = B.DEFAULT, delay = 1.6,
            screen = function()
                local t = now()
                if t - screenAt >= 1 then screenAt = t Float.display(g, screenRect) end
                return screenRect
            end,
            neighbors = lay and function(out) return lay.others(B.KEY, out) end or nil,
            load = function()
                local st = env.settings()
                local x, y = tonumber(st.btn_x) or 0, tonumber(st.btn_y) or 0
                if x ~= 0 or y ~= 0 then return x, y end
                return nil
            end,
            save = function(x, y)
                local st = env.settings()
                st.btn_x, st.btn_y = x, y
                env.save()
            end,
        })
        O.float = fl
    end

    local function body(g)
        if fl then
            local r = fl.after(g)
            if r.w > 0 then
                local mine = O.state.rect
                mine.x, mine.y, mine.w, mine.h = r.x, r.y, r.w, r.h
                if env.layout then env.layout.set(B.KEY, r.x, r.y, r.w, r.h, 'btn') end
            end
        end
        SIZE[1], SIZE[2] = sc(B.SIZE[1]), sc(B.SIZE[2])
        local hit = g.Button(B.ID, SIZE)
        if fl then hit = fl.item(g, hit) end
        if g.IsItemHovered and g.IsItemHovered() and g.SetTooltip then g.SetTooltip('Open or close the Gambits window. Drag me anywhere.') end
        if hit == true then env.toggle() end
    end

    function O.draw(g)
        if not O.shown() then
            if env.layout then env.layout.clear(B.KEY) end
            return
        end
        make(g)
        if fl then fl.before(g) end
        local t = env.theme and env.theme()
        if Float then Float.push_button_look(g, t, env.scale and env.scale() or 1, 1, token) else token.colors, token.vars = 0, 0 end
        open[1] = true
        local flags = flag('ImGuiWindowFlags_NoTitleBar') + flag('ImGuiWindowFlags_NoResize') + flag('ImGuiWindowFlags_NoScrollbar')
            + flag('ImGuiWindowFlags_NoCollapse') + flag('ImGuiWindowFlags_AlwaysAutoResize') + flag('ImGuiWindowFlags_NoSavedSettings')
            + flag('ImGuiWindowFlags_NoFocusOnAppearing')
        local okBegin, err = pcall(g.Begin, B.WIN, open, flags)
        local ok = okBegin
        if okBegin then
            ok, err = pcall(body, g)
            g.End()
        end
        if Float then Float.pop_button_look(g, token) end
        if not ok then error(err, 0) end
    end

    return O
end

return B

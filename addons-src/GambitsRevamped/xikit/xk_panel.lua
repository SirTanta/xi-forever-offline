--[[
xk_panel.lua: the parser and the rate limited command queue for the Squads data lines of xikit (shared by every addon that shows a squad).

THE LINES (the server answers a panel request with these, one per line, each starting with the tag `squadpanel:`):
  <slot>|<name>|<main job>|<main lv>|<sub job or ->|<sub lv>|<role>|<mode>|<1 out now>|<switch mask>        a mate (mask bit 1 melee, 2 ranged, 4 ja, 8 magic)
  camp|<on>|<puller slot, 0 = you>|<paused>|<pulls>     campbots|<names or ->|<bot puller or ->     campwant|<kinds or ->     campmob|<name>|<lo>|<hi>|<count>|<fits>
  engage|<1 first>     auto|<1 on>     adv|<follow 0-2>|<rest 0/1>|<order or ->     plvl|<low>|<high>|<own 0/1>     delay|<slot>|<secs>     cd|<slot>|<secs>
  opt|<slot>|<size 0-3>|<ws TP, 0 chain>|<ws name or ->|<range 0-3>|<usable ws, comma list or ->
  blu|..  blus|..  blue|<slot>      gl|..  gle|..      (Blue Mage set, gear picker answers)
  end                                                    closes one answer: the collected state replaces the last one
ADDITIVE lines of hook level 2 (an old server never sends them; unknown lines are ignored):
  profile|<slot>|<field>=<value>;<field>=<value>         the profile of one mate (xk_profiles)
  srv|<version>|<hook level>|<behavior revamped|original>|<transport 0/1>   what the server side can do, once per answer
  buff|<retail|extended>   the server's Buff range switch (set in the launcher; read only here); P.state.buff
  gv|<slot>|<kind>|...                                   the gear view of one mate (xk_gear_model): handed to P.extra, never part of the state
  beh|<key>|<on|off|mixed>|<label>                       the built in squad AI switches (the squad wide hand off button; P.state.behs, nil from an older server)
  chan|<n>                                               the non chat channel the server module answers (0 none)
  ord|<0/1>                                              1 = the server has the squad orders `!squad attack` and `!squad stop` (the Ask window's Orders); state.ord
  fam|<family,family,...>                                the row families the server built (a control whose family is not listed stays disabled)
options|<keep>|<gil>|<vendor>|<timer>|<tactician>     the squad wide option values (shown only when the line arrives)
speaker|<0/1>                                          1 = the Squad Speaker's lines carry auto-translate phrases (squad wide)
wsp|<slot>|<job>|<pick>|<use>|<note>|<id:Name,...>     the weapon skill pick list of one mate: her saved pick (0 = Auto), the id she uses now, a note
                                                      (none | unusable | area) and the weapon skills she can use now ('-' none); state.wsp[slot]
  In the profile line three keys carry lists: speaker=on (the Squad Speaker is on for that mate), muted=<topic,topic>, uses=<item,item>.

  P = require('xk_panel').new()
  P.feed(payload)        one line without the tag; returns true when it was understood
  P.state                the last COMPLETE state: { mates = {...}, camp, engage, auto, adv, opts = {[slot]}, ready = {[slot] = os time}, profiles = {[slot]}, srv, ... }
  P.incoming             the state being collected

  Q = P.queue(interval)  Q.add(text [, delay]) Q.tick(now, can_send) -> text or nil   at most one line per interval (default 2.2 s), the same waiting
                         line is not queued twice, a refresh (`!squad panel`) replaces a waiting refresh, at most 12 lines wait
]]

local P = { VERSION = 1, INTERVAL = 2.2, QUEUE_MAX = 12 }

local function num(v) return tonumber(v) end

function P.new()
    local self = { state = { mates = {}, opts = {}, ready = {}, profiles = {} }, incoming = nil, lines = 0, unknown = 0 }

    local function inc()
        if not self.incoming then self.incoming = { mates = {}, opts = {}, ready = {}, profiles = {}, delay = {}, blu = nil } end
        return self.incoming
    end

    function self.feed(payload)
        payload = tostring(payload or '')
        self.lines = self.lines + 1

        -- Blue Mage set
        local bs, bsl, bpt, bused, bauto = payload:match('^blu|(%d+)|(%d+)|(%d+)|(%d+)|(%d+)$')
        if bs then
            self.state.blu = { slot = num(bs), slots = num(bsl), points = num(bpt), used = num(bused), auto = bauto == '1', list = {}, done = false }
            return true
        end
        local ks, kid, kname, klv, kpt, kset = payload:match('^blus|(%d+)|(%d+)|([^|]+)|(%d+)|(%d+)|(%d+)$')
        if ks then
            local b = self.state.blu
            if b and b.slot == num(ks) then b.list[#b.list + 1] = { id = num(kid), name = (kname:gsub('_', ' ')), level = num(klv), points = num(kpt), set = kset == '1' } end
            return true
        end
        local es2 = payload:match('^blue|(%d+)$')
        if es2 then
            if self.state.blu and self.state.blu.slot == num(es2) then self.state.blu.done = true end
            return true
        end
        -- gear picker
        local gs, ge, gid, glv, gname = payload:match('^gl|(%d+)|(%d+)|(%d+)|(%d+)|(.+)$')
        if gs then
            local g = self.state.gear
            if g and g.slot == num(gs) and g.eq == num(ge) then g.items[#g.items + 1] = { id = num(gid), level = num(glv), name = gname } end
            return true
        end
        local gls, gle, glc = payload:match('^gle|(%d+)|(%-?%d+)|(%d+)$')
        if gls then
            local g = self.state.gear
            if g and g.slot == num(gls) and g.eq == num(gle) then g.done, g.total = true, num(glc) end
            return true
        end

        if payload == 'end' then
            local done = self.incoming or { mates = {}, opts = {}, ready = {}, profiles = {}, delay = {} }
            -- keep what an answer without that line does not carry (an older server): the previous srv and chan stay
            done.srv = done.srv or self.state.srv
            done.chan = done.chan or self.state.chan
            done.ord = done.ord or self.state.ord
            done.buff = done.buff or self.state.buff
            done.speaker = done.speaker or self.state.speaker
            done.fam = done.fam or self.state.fam
            done.options = done.options or self.state.options
            done.blu, done.gear = self.state.blu, self.state.gear
            self.state = done
            self.incoming = nil
            self.answers = (self.answers or 0) + 1
            return true
        end

        local c_on, c_puller, c_paused, c_pulls = payload:match('^camp|([01])|(%d+)|([01])|(%d+)$')
        if c_on then
            inc().camp = { on = c_on == '1', puller = num(c_puller), paused = c_paused == '1', pulls = num(c_pulls), kinds = {}, wants = {}, bots = {} }
            return true
        end
        local cbn, cbp = payload:match('^campbots|([^|]*)|([^|]*)$')
        if cbn then
            local camp = inc().camp
            if camp then
                camp.bots = {}
                if cbn ~= '-' then for n in cbn:gmatch('[^,]+') do camp.bots[#camp.bots + 1] = n end end
                camp.botPuller = cbp ~= '-' and cbp or nil
            end
            return true
        end
        local engage = payload:match('^engage|([01])$')
        if engage then inc().engage = engage == '1' and 'first' or 'normal' return true end
        local auto = payload:match('^auto|([01])$')
        if auto then inc().auto = auto == '1' return true end
        local af, ar, ao = payload:match('^adv|(%d)|([01])|([%d-]+)$')
        if af then
            local i = inc()
            i.adv = { follow = num(af), rest = ar == '1', order = ao ~= '-' and ao or nil, delay = i.delay }
            return true
        end
        local cs, csec = payload:match('^cd|(%d+)|(%d+)$')
        if cs then inc().ready[num(cs)] = (os.time and os.time() or 0) + num(csec) return true end
        local plo, phi, pown = payload:match('^plvl|(%-?%d+)|(%-?%d+)|([01])$')
        if plo then
            local i = inc()
            i.pull = { low = num(plo), high = num(phi), own = pown == '1' }
            return true
        end
        local ds, dsec = payload:match('^delay|(%d+)|(%d+)$')
        if ds then
            local i = inc()
            i.delay[num(ds)] = num(dsec)
            return true
        end
        local os_, osize, otp, ows, orange, olist = payload:match('^opt|(%d+)|(%d+)|(%d+)|([^|]+)|(%d+)|(.*)$')
        if os_ then
            local list = {}
            for name in tostring(olist):gmatch('[^,]+') do if name ~= '-' then list[#list + 1] = (name:gsub('_', ' ')) end end
            inc().opts[num(os_)] = { size = num(osize), tp = num(otp), ws = ows ~= '-' and (ows:gsub('_', ' ')) or nil, range = num(orange), list = list }
            return true
        end
        local want = payload:match('^campwant|(.+)$')
        if want then
            local camp = inc().camp
            if camp then
                camp.want = want ~= '-' and want or nil
                camp.wants = {}
                for name in tostring(want):gmatch('[^,]+') do
                    name = name:match('^%s*(.-)%s*$')
                    if name ~= '' and name ~= '-' then camp.wants[(name:lower():gsub('_', ' '))] = true end
                end
            end
            return true
        end
        local mname, mlo, mhi, mcount, mfits = payload:match('^campmob|([^|]+)|(%d+)|(%d+)|(%d+)|([01])$')
        if mname then
            local camp = inc().camp
            if camp then camp.kinds[#camp.kinds + 1] = { name = mname, lo = num(mlo), hi = num(mhi), count = num(mcount), fits = mfits == '1' } end
            return true
        end
        -- hook level 2 additions
        local ps, pbody = payload:match('^profile|(%d+)|(.*)$')
        if ps then
            local t = {}
            for k, v in tostring(pbody):gmatch('([%w_]+)=([^;]*)') do t[k] = v end
            inc().profiles[num(ps)] = t
            return true
        end
        local sv, shook, sbeh, strn = payload:match('^srv|([%w%.]+)|(%d+)|(%a+)|([01])$')
        if sv then
            inc().srv = { version = sv, hooks = num(shook), behavior = sbeh, transport = strn == '1' }
            return true
        end
        local bkey, bstate, blabel = payload:match('^beh|([%w_]+)|(%a+)|(.+)$')
        if bkey then
            local i = inc()
            i.behs = i.behs or {}
            i.behs[#i.behs + 1] = { key = bkey, state = bstate, label = blabel }
            return true
        end
        local bf = payload:match('^buff|(%a+)$')
        if bf then inc().buff = (bf == 'retail') and 'retail' or 'extended' return true end
        local ch = payload:match('^chan|(%d+)$')
        if ch then inc().chan = num(ch) return true end
        local od = payload:match('^ord|([01])$')
        if od then inc().ord = num(od) return true end
        local fam = payload:match('^fam|([%w_,]*)$')
        if fam then
            local set = {}
            for name in fam:gmatch('[%w_]+') do set[name] = true end
            inc().fam = set
            return true
        end
        local ok1, ok2, ok3, ok4, ok5 = payload:match('^options|(%a+)|(%a+)|(%a+)|(%a+)|(%a+)$')
        if ok1 then inc().options = { keep = ok1, gil = ok2, vendor = ok3, timer = ok4, tactician = ok5 } return true end
        local wslot, wjob, wpick, wuse, wnote, wlist = payload:match('^wsp|(%d+)|([^|]*)|(%d+)|(%d+)|([%w_]*)|(.*)$')
        if wslot then
            local list = {}
            for id, name in tostring(wlist):gmatch('(%d+):([^,]+)') do list[#list + 1] = { id = num(id), name = (name:gsub('_', ' ')) } end
            local i = inc()
            i.wsp = i.wsp or {}
            i.wsp[num(wslot)] = { job = wjob, pick = num(wpick), use = num(wuse), note = (wnote ~= '' and wnote ~= 'none') and wnote or nil, list = list }
            return true
        end
        local at = payload:match('^speaker|([01])$')
        if at then inc().speaker = { at = at == '1' } return true end
        -- a mate
        local slot, name, mj, ml, sj, sl, role, mode, called, mask = payload:match('^(%d+)|([^|]+)|([^|]+)|(%d+)|([^|]+)|(%d+)|(%a+)|(%a+)|([01])|?(%d*)$')
        if slot then
            local i = inc()
            i.mates[#i.mates + 1] = { slot = num(slot), name = name, main = mj, mainLevel = num(ml), sub = sj, subLevel = num(sl), role = role, mode = mode, out = called == '1', switches = num(mask) }
            return true
        end
        -- lines of a part that lives beside the panel (the gear view): the owner hooks in here and says whether it took the line
        if self.extra and self.extra(payload) then return true end
        self.unknown = self.unknown + 1
        return false
    end

    -- the mate of a slot in the last complete state
    function self.mate(slot)
        for _, m in ipairs(self.state.mates) do if m.slot == slot then return m end end
        return nil
    end

    -- the same, with what the other lines say about it: delay, opt, cd, profile
    function self.mate_full(slot)
        local m = self.mate(slot)
        if not m then return nil end
        local s = self.state
        local out = {}
        for k, v in pairs(m) do out[k] = v end
        out.delay = s.adv and s.adv.delay and s.adv.delay[slot] or (s.delay and s.delay[slot]) or 0
        out.opt = s.opts[slot]
        out.readyAt = s.ready[slot]
        out.profile = s.profiles[slot] or {}
        out.wsp = s.wsp and s.wsp[slot] or nil
        return out
    end

    return self
end

-- ---------------------------------------------------------------- the queue
function P.queue(interval)
    local Q = { list = {}, last = -1000, interval = interval or P.INTERVAL, dropped = 0 }
    local function refresh(text) return text == '!squad panel' or text == '!squad panel sr' or text == '!wf panel' or text == '!br panel' end
    -- the gear view: a new selection (`gv try`) replaces the waiting ones of the same mate (and their `gv add` lines), a new picker request replaces
    -- the waiting one: only the last swap matters, so a quick run of swaps sends one line, not twelve
    local function gear_key(text)
        local slot, verb = tostring(text):match('^!squad profile (%d+) gv (%a+)')
        if verb == 'try' then return 'sel' .. slot end
        if verb == 'pick' then return 'pick' .. slot end
        return nil
    end

    function Q.add(text, delay)
        text = tostring(text)
        for _, it in ipairs(Q.list) do
            if it.text == text then return false end -- the same line is already waiting
        end
        local gk = gear_key(text)
        if gk then
            local slot = text:match('^!squad profile (%d+)')
            for i = #Q.list, 1, -1 do
                local other = Q.list[i].text
                local ok = gear_key(other)
                local verb = other:match('^!squad profile ' .. slot .. ' gv (%a+)')
                if (ok == gk) or (gk:sub(1, 3) == 'sel' and verb == 'add') then table.remove(Q.list, i) end
            end
        end
        if refresh(text) then
            for i, it in ipairs(Q.list) do if refresh(it.text) then table.remove(Q.list, i) break end end
        end
        if #Q.list >= P.QUEUE_MAX then
            -- make room: a waiting refresh goes first (it is asked again by the next one)
            local dropped
            for i, it in ipairs(Q.list) do if refresh(it.text) then table.remove(Q.list, i) dropped = true break end end
            if not dropped then Q.dropped = Q.dropped + 1 return false end
        end
        Q.list[#Q.list + 1] = { text = text, after = delay or 0 }
        return true
    end

    -- the menu's own asks (the list, a sheet, the Actions check): nobody waits for these, a click goes first
    local function ask_only(text) return text == '!squad panel' or text == '!squad panel sr' or text == '!wf panel' or text == '!br panel' or text:find('^!squad sheet') ~= nil or text == '!actions' end

    -- the next line to send now, or nil. A click goes before any refresh that is due; the gap counts from any line sent.
    function Q.tick(now, can_send)
        if #Q.list == 0 or can_send == false then return nil end
        for _, it in ipairs(Q.list) do
            if it.due == nil then it.due = now + (it.after or 0) end
        end
        if now - Q.last < Q.interval then return nil end
        local pick, refreshAt
        for i, it in ipairs(Q.list) do
            if now >= it.due then
                if not ask_only(it.text) then pick = i break end
                refreshAt = refreshAt or i
            end
        end
        pick = pick or refreshAt
        if not pick then return nil end
        local it = table.remove(Q.list, pick)
        Q.last = now
        return it.text
    end

    function Q.pending() return #Q.list end
    function Q.clear() Q.list = {} end
    return Q
end

return P

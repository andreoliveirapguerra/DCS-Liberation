--[[ DCS Liberation plugin: fly the tanker from the cockpit (F10 -> TANKER).

Pick one of the tankers actually airborne, then move it:

    TANKER
      Texaco (KC-135)
        Altitude   +-5, +-10, +-100, +-1000 ft, and "match my altitude"
        Velocity   the same steps in knots true, and "match my speed"
        Reset      back to the altitude and speed the mission gave it
        Info       altitude, bearing and range from you, TACAN, airspeed

Altitude and speed are commanded through the controller (setAltitude /
setSpeed), so the tanker keeps the racetrack the mission gave it.

Racetrack by map markers: whoever is in the JTAC/operator (Combined Arms)
slot puts two F10 map markers with the text

    tanker:start
    tanker:end

and the nearest friendly tanker to the start marker flies a racetrack between
them. To pick a specific tanker, add its group name (or part of it) to BOTH
markers, e.g. "tanker:start Texaco" and "tanker:end Texaco". Moving or
deleting a marker re-plans (or ignores) the racetrack the next time the
markers are read. Altitude and speed are the ones last commanded (or what the
tanker is flying now).

Options (set in the Liberation plugin options):
    markersjtaconly  ignore markers placed from inside an aircraft/helicopter
    debug            extra messages
]]

TankerControl = TankerControl or {}

TankerControl.config = {
    interval = 10,          -- seconds between menu passes
    root = "TANKER",
    steps = { 1000, 100, 10, 5 },
    altitudeFt = { min = 1000, max = 45000 },
    speedKts = { min = 120, max = 600 },
    types = {
        ["KC-135"] = true, ["KC135MPRS"] = true, ["KC130"] = true,
        ["KC130J"] = true, ["IL-78M"] = true, ["S-3B Tanker"] = true,
        ["A6E"] = true, ["KC-135MPRS"] = true, ["KC_135MPRS"] = true,
    },
    maxTankers = 9,         -- F10 holds ten items to a level
    startTag = "tanker:start",
    endTag = "tanker:end",
    markerInterval = 5,     -- seconds between marker passes
}

-- group name -> { altitudeFt, speedKts } we have commanded
TankerControl.commanded = {}
-- player group id -> { root, signature, playerName }
TankerControl.menus = {}
-- map mark id -> { text, pos, coalition, initiator }
TankerControl.marks = {}
-- name key -> signature of the racetrack already applied
TankerControl.applied = {}

local FT = 3.28084
local KTS = 1.94384

local function option(name, default)
    local ok, value = pcall(function()
        return dcsLiberation.plugins.tankercontrol[name]
    end)
    if ok and value ~= nil then return value end
    return default
end

local function log(fmt, ...)
    env.info("DCSLiberation|TankerControl - " .. string.format(fmt, ...))
end

local function protect(label, fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then log("%s failed: %s", label, tostring(err)) end
end

local function clamp(value, bounds)
    if value < bounds.min then return bounds.min, true end
    if value > bounds.max then return bounds.max, true end
    return value, false
end

local function commas(number)
    local text = string.format("%d", number)
    local out = text:reverse():gsub("(%d%d%d)", "%1,"):reverse()
    return (out:gsub("^,", ""))
end

-- ------------------------------------------------------------- the world

local function isTanker(unit)
    local ok, desc = pcall(function() return unit:getDesc() end)
    if ok and desc and desc.attributes and desc.attributes["Tankers"] then
        return true
    end
    local typeOk, typeName = pcall(function() return unit:getTypeName() end)
    return typeOk and TankerControl.config.types[typeName] == true
end

--- Every tanker of one coalition in the world right now, stable order.
function TankerControl.tankers(side)
    local found = {}
    pcall(function()
        for _, group in pairs(coalition.getGroups(side, Group.Category.AIRPLANE) or {}) do
            for _, unit in pairs(group:getUnits() or {}) do
                if unit:isExist() and (unit:getLife() or 0) > 1 and isTanker(unit) then
                    found[#found + 1] = {
                        group = group:getName(), unit = unit:getName(),
                        type = unit:getTypeName(),
                    }
                    break -- one entry per group
                end
            end
        end
    end)
    table.sort(found, function(a, b) return a.group < b.group end)
    while #found > TankerControl.config.maxTankers do
        table.remove(found)
    end
    return found
end

local function unitOf(name)
    local ok, unit = pcall(function()
        local u = Unit.getByName(name)
        if u and u:isExist() then return u end
        return nil
    end)
    return ok and unit or nil
end

local function controllerOf(groupName)
    local ok, controller = pcall(function()
        local group = Group.getByName(groupName)
        return group and group:getController() or nil
    end)
    return ok and controller or nil
end

local function distance2D(a, b)
    local dx, dz = a.x - b.x, a.z - b.z
    return math.sqrt(dx * dx + dz * dz)
end

local function bearing(from, to)
    local deg = math.deg(math.atan2(to.z - from.z, to.x - from.x))
    if deg < 0 then deg = deg + 360 end
    return deg
end

-- ------------------------------------------------------------- live state

function TankerControl.flying(unitName)
    local unit = unitOf(unitName)
    if not unit then return nil end
    local reading = {}
    pcall(function()
        local point = unit:getPoint()
        reading.point = { x = point.x, y = point.y, z = point.z }
        reading.altitudeFt = point.y * FT
    end)
    pcall(function()
        local v = unit:getVelocity()
        reading.speedKts = math.sqrt(v.x * v.x + v.y * v.y + v.z * v.z) * KTS
    end)
    if not reading.point then return nil end
    return reading
end

--- The orbit/route numbers the mission gave this group (env.mission), or nil.
local function missionRoute(groupName)
    local found
    pcall(function()
        for _, coal in pairs(env.mission.coalition) do
            for _, country in pairs(coal.country or {}) do
                for _, category in pairs({ "plane", "helicopter" }) do
                    for _, group in pairs((country[category] or {}).group or {}) do
                        if group.name == groupName then found = group return end
                    end
                end
            end
        end
    end)
    return found
end

--- { altitudeFt, speedKts } the mission file asked of this tanker, or nil.
function TankerControl.defaults(groupName)
    local group = missionRoute(groupName)
    local first = group and group.route and group.route.points
        and group.route.points[1]
    if not first then return nil end
    local altitude, speed
    local tasks = first.task and first.task.params and first.task.params.tasks
    for _, task in pairs(tasks or {}) do
        if task.id == "Orbit" and task.params then
            altitude = tonumber(task.params.altitude) or altitude
            speed = tonumber(task.params.speed) or speed
        end
    end
    altitude = altitude or tonumber(first.alt)
    speed = speed or tonumber(first.speed)
    if not altitude and not speed then return nil end
    return {
        altitudeFt = altitude and math.floor(altitude * FT + 0.5) or nil,
        speedKts = speed and math.floor(speed * KTS + 0.5) or nil,
    }
end

--- The beacon the mission gave it: { channel, mode, callsign }, or nil.
function TankerControl.tacan(groupName)
    local group = missionRoute(groupName)
    local first = group and group.route and group.route.points
        and group.route.points[1]
    local tasks = first and first.task and first.task.params
        and first.task.params.tasks
    for _, task in pairs(tasks or {}) do
        local action = task.params and task.params.action
        if action and action.id == "ActivateBeacon" and action.params then
            return {
                channel = action.params.channel,
                mode = action.params.modeChannel or "X",
                callsign = action.params.callsign,
            }
        end
    end
    return nil
end

--- What we last told it, else the mission's numbers, else what it flies now.
function TankerControl.current(tanker)
    local held = TankerControl.commanded[tanker.group]
    if held and held.altitudeFt and held.speedKts then return held end
    local defaults = TankerControl.defaults(tanker.group) or {}
    local live = TankerControl.flying(tanker.unit) or {}
    local out = {
        altitudeFt = (held and held.altitudeFt) or defaults.altitudeFt
            or (live.altitudeFt and math.floor(live.altitudeFt + 0.5)),
        speedKts = (held and held.speedKts) or defaults.speedKts
            or (live.speedKts and math.floor(live.speedKts + 0.5)),
    }
    TankerControl.commanded[tanker.group] = out
    return out
end

-- -------------------------------------------------------------- commands

function TankerControl.setAltitude(tanker, feet)
    local wanted, clamped = clamp(math.floor(feet + 0.5), TankerControl.config.altitudeFt)
    local controller = controllerOf(tanker.group)
    if not controller then return nil end
    local ok = pcall(function() controller:setAltitude(wanted / FT, true, "BARO") end)
    if not ok then return nil end
    TankerControl.current(tanker).altitudeFt = wanted
    return wanted, clamped
end

function TankerControl.setSpeed(tanker, knots)
    local wanted, clamped = clamp(math.floor(knots + 0.5), TankerControl.config.speedKts)
    local controller = controllerOf(tanker.group)
    if not controller then return nil end
    local ok = pcall(function() controller:setSpeed(wanted / KTS, true) end)
    if not ok then return nil end
    TankerControl.current(tanker).speedKts = wanted
    return wanted, clamped
end

local function say(groupId, text, seconds)
    pcall(trigger.action.outTextForGroup, groupId, text, seconds or 15)
end

local function sayCoalition(side, text, seconds)
    pcall(trigger.action.outTextForCoalition, side, text, seconds or 15)
end

local function playerUnit(groupId)
    local found
    pcall(function()
        for _, side in ipairs({ coalition.side.BLUE, coalition.side.RED }) do
            for _, group in pairs(coalition.getGroups(side) or {}) do
                if group:getID() == groupId then
                    for _, unit in pairs(group:getUnits() or {}) do
                        if unit:isExist() then found = unit return end
                    end
                end
            end
        end
    end)
    return found
end

local function liveTanker(args)
    for _, tanker in ipairs(TankerControl.tankers(args.side)) do
        if tanker.group == args.group then return tanker end
    end
    return nil
end

function TankerControl.onStep(args)
    protect("tanker step", function()
        local tanker = liveTanker(args)
        if not tanker then return say(args.groupId, "That tanker is no longer airborne.") end
        local held = TankerControl.current(tanker)
        if args.what == "altitude" then
            local given, clamped = TankerControl.setAltitude(tanker, (held.altitudeFt or 0) + args.delta)
            if not given then return say(args.groupId, tanker.group .. " is not taking orders.") end
            say(args.groupId, string.format("%s: altitude %s ft%s.", tanker.group,
                commas(given), clamped and " (as high/low as it will go)" or ""))
        else
            local given, clamped = TankerControl.setSpeed(tanker, (held.speedKts or 0) + args.delta)
            if not given then return say(args.groupId, tanker.group .. " is not taking orders.") end
            say(args.groupId, string.format("%s: %d kt true%s.", tanker.group,
                given, clamped and " (as fast/slow as it will go)" or ""))
        end
    end)
end

function TankerControl.onMatch(args)
    protect("tanker match", function()
        local tanker = liveTanker(args)
        if not tanker then return say(args.groupId, "That tanker is no longer airborne.") end
        local unit = playerUnit(args.groupId)
        if not unit then return say(args.groupId, "I cannot see your aircraft.") end
        if args.what == "altitude" then
            local feet
            pcall(function() feet = unit:getPoint().y * FT end)
            if not feet then return say(args.groupId, "I cannot read your altitude.") end
            local given, clamped = TankerControl.setAltitude(tanker, feet)
            if not given then return say(args.groupId, tanker.group .. " is not taking orders.") end
            say(args.groupId, string.format("%s: matching you at %s ft%s.", tanker.group,
                commas(given), clamped and " (as close as it will go)" or ""))
        else
            local knots
            pcall(function()
                local v = unit:getVelocity()
                knots = math.sqrt(v.x * v.x + v.y * v.y + v.z * v.z) * KTS
            end)
            if not knots then return say(args.groupId, "I cannot read your speed.") end
            local given, clamped = TankerControl.setSpeed(tanker, knots)
            if not given then return say(args.groupId, tanker.group .. " is not taking orders.") end
            say(args.groupId, string.format("%s: matching you at %d kt true%s.", tanker.group,
                given, clamped and " (as close as it will go)" or ""))
        end
    end)
end

function TankerControl.onReset(args)
    protect("tanker reset", function()
        local tanker = liveTanker(args)
        if not tanker then return say(args.groupId, "That tanker is no longer airborne.") end
        local defaults = TankerControl.defaults(tanker.group)
        if not defaults or not (defaults.altitudeFt or defaults.speedKts) then
            TankerControl.commanded[tanker.group] = nil
            return say(args.groupId, tanker.group ..
                " has no orbit in the mission file to reset to - leaving it as it is.")
        end
        local parts = {}
        if defaults.altitudeFt then
            local given = TankerControl.setAltitude(tanker, defaults.altitudeFt)
            if given then parts[#parts + 1] = commas(given) .. " ft" end
        end
        if defaults.speedKts then
            local given = TankerControl.setSpeed(tanker, defaults.speedKts)
            if given then parts[#parts + 1] = string.format("%d kt true", given) end
        end
        say(args.groupId, string.format("%s: back to %s.", tanker.group,
            #parts > 0 and table.concat(parts, ", ") or "its own settings"))
    end)
end

function TankerControl.onInfo(args)
    protect("tanker info", function()
        local tanker = liveTanker(args)
        if not tanker then return say(args.groupId, "That tanker is no longer airborne.") end
        local live = TankerControl.flying(tanker.unit)
        if not live then return say(args.groupId, tanker.group .. " is off the scope.") end
        local lines = { string.format("%s (%s)", tanker.group, tanker.type) }
        lines[#lines + 1] = string.format("  Altitude   %s ft", commas(live.altitudeFt or 0))
        lines[#lines + 1] = string.format("  Airspeed   %d kt true", math.floor((live.speedKts or 0) + 0.5))

        local unit = playerUnit(args.groupId)
        local from
        pcall(function() from = unit and unit:getPoint() end)
        if from then
            lines[#lines + 1] = string.format("  Bearing    %03d true at %.0f nm",
                math.floor(bearing(from, live.point) + 0.5) % 360,
                distance2D(from, live.point) / 1852.0)
        else
            lines[#lines + 1] = "  Bearing    (I cannot see your aircraft)"
        end

        local beacon = TankerControl.tacan(tanker.group)
        lines[#lines + 1] = beacon and beacon.channel
            and string.format("  TACAN      %d%s %s", beacon.channel, tostring(beacon.mode),
                tostring(beacon.callsign or ""))
            or "  TACAN      none in the mission file"

        local held = TankerControl.commanded[tanker.group]
        if held and (held.altitudeFt or held.speedKts) then
            lines[#lines + 1] = string.format("  Ordered    %s ft, %d kt true",
                commas(held.altitudeFt or 0), held.speedKts or 0)
        end
        local race = TankerControl.racetracks and TankerControl.racetracks[tanker.group]
        if race then
            lines[#lines + 1] = string.format("  Racetrack  %03d true, %.0f nm legs (from markers)",
                math.floor(bearing(race.a, race.b) + 0.5) % 360, distance2D(race.a, race.b) / 1852.0)
        end
        say(args.groupId, table.concat(lines, "\n"), 20)
    end)
end

-- ------------------------------------------------------------- racetrack

TankerControl.racetracks = {}

--- Re-task a tanker to a racetrack between two world points (x, z).
function TankerControl.flyRacetrack(tanker, a, b)
    local controller = controllerOf(tanker.group)
    local live = TankerControl.flying(tanker.unit)
    if not controller or not live then return false end
    local held = TankerControl.current(tanker)
    local altitude = (held.altitudeFt or math.floor(live.altitudeFt)) / FT
    local speed = (held.speedKts or math.floor(live.speedKts)) / KTS

    local route = {
        points = {
            [1] = {
                x = live.point.x, y = live.point.z,
                alt = altitude, alt_type = "BARO",
                speed = speed, type = "Turning Point", action = "Turning Point",
                task = {
                    id = "ComboTask",
                    params = { tasks = {
                        [1] = { enabled = true, auto = false, number = 1, id = "Tanker", params = {} },
                        [2] = { enabled = true, auto = false, number = 2, id = "Orbit",
                                params = {
                                    pattern = "Race-Track",
                                    point = { x = a.x, y = a.z },
                                    point2 = { x = b.x, y = b.z },
                                    speed = speed, altitude = altitude,
                                } },
                    } },
                },
            },
        },
    }
    local ok, err = pcall(function()
        controller:setTask({ id = "Mission", params = { route = route } })
    end)
    if not ok then log("racetrack for %s failed: %s", tanker.group, tostring(err)) return false end
    TankerControl.racetracks[tanker.group] = { a = a, b = b }
    return true
end

local function markerAllowed(mark)
    if not option("markersjtaconly", true) then return true end
    local initiator = mark.initiator
    if not initiator then return true end -- JTAC / game master / observer
    local ok, category = pcall(function() return initiator:getCategory() end)
    if not ok then return true end
    -- Unit.Category: AIRPLANE=0, HELICOPTER=1, GROUND_UNIT=2, SHIP=3, STRUCTURE=4
    return category ~= Unit.Category.AIRPLANE and category ~= Unit.Category.HELICOPTER
end

--- "tanker:start Texaco" -> "start", "texaco"; nil for anything else.
local function parseTag(text)
    if type(text) ~= "string" then return nil end
    local lowered = text:lower():gsub("^%s+", ""):gsub("%s+$", "")
    local cfg = TankerControl.config
    for kind, tag in pairs({ start = cfg.startTag, ["end"] = cfg.endTag }) do
        if lowered:sub(1, #tag) == tag then
            local rest = lowered:sub(#tag + 1):gsub("^[%s:]+", ""):gsub("%s+$", "")
            return kind, rest
        end
    end
    return nil
end

local SIDES = { coalition.side.BLUE, coalition.side.RED }

--- Look at every stored mark and apply a racetrack for each coalition/name
--- that now has both a start and an end.
function TankerControl.evaluateMarks()
    for _, side in ipairs(SIDES) do
        local bucket = {}
        for id, mark in pairs(TankerControl.marks) do
            local kind, name = parseTag(mark.text)
            local belongs = mark.coalition == side or mark.coalition == -1
                or mark.coalition == nil or mark.coalition == coalition.side.NEUTRAL
            if kind and belongs and markerAllowed(mark) then
                bucket[name] = bucket[name] or {}
                local best = bucket[name][kind]
                if not best or id > best.id then
                    bucket[name][kind] = { id = id, pos = mark.pos }
                end
            end
        end
        for name, pair in pairs(bucket) do
            if pair.start and pair["end"] then
                local key = side .. "|" .. name
                local sig = string.format("%d:%d:%.0f,%.0f,%.0f,%.0f", pair.start.id, pair["end"].id,
                    pair.start.pos.x, pair.start.pos.z, pair["end"].pos.x, pair["end"].pos.z)
                if TankerControl.applied[key] ~= sig then
                    TankerControl.applied[key] = sig
                    TankerControl.applyRacetrack(side, name, pair.start.pos, pair["end"].pos)
                end
            end
        end
    end
end

function TankerControl.applyRacetrack(side, name, a, b)
    local candidates = {}
    for _, tanker in ipairs(TankerControl.tankers(side)) do
        if name == "" or tanker.group:lower():find(name, 1, true) then
            local live = TankerControl.flying(tanker.unit)
            if live then
                candidates[#candidates + 1] = { tanker = tanker, range = distance2D(live.point, a) }
            end
        end
    end
    if #candidates == 0 then
        return sayCoalition(side, name == ""
            and "Tanker racetrack: no tanker is airborne to fly it."
            or ("Tanker racetrack: no airborne tanker matches '" .. name .. "'."))
    end
    table.sort(candidates, function(p, q) return p.range < q.range end)
    local tanker = candidates[1].tanker
    if TankerControl.flyRacetrack(tanker, a, b) then
        sayCoalition(side, string.format(
            "%s: racetrack set between the markers, %03d true, %.0f nm legs.",
            tanker.group, math.floor(bearing(a, b) + 0.5) % 360, distance2D(a, b) / 1852.0), 20)
    else
        sayCoalition(side, tanker.group .. " is not taking orders.")
    end
end

-- Map mark events
TankerControl.eventHandler = {}
function TankerControl.eventHandler:onEvent(event)
    protect("tanker mark event", function()
        local E = world.event
        if event.id == E.S_EVENT_MARK_ADDED or event.id == E.S_EVENT_MARK_CHANGE then
            TankerControl.marks[event.idx] = {
                text = event.text, pos = event.pos, coalition = event.coalition,
                initiator = event.initiator,
            }
        elseif event.id == E.S_EVENT_MARK_REMOVED then
            TankerControl.marks[event.idx] = nil
        else
            return
        end
        if option("debug", false) then
            log("mark %s: %s", tostring(event.idx), tostring(event.text))
        end
        TankerControl.markDirty = true
    end)
end

function TankerControl.markPass()
    if TankerControl.markDirty then
        TankerControl.markDirty = false
        protect("tanker marks", TankerControl.evaluateMarks)
    end
    return timer.getTime() + TankerControl.config.markerInterval
end

-- ------------------------------------------------------------------ menu

function TankerControl.signature(tankers)
    local parts = {}
    for _, tanker in ipairs(tankers) do
        parts[#parts + 1] = tanker.group .. ":" .. tostring(tanker.type)
    end
    return table.concat(parts, "|")
end

function TankerControl.buildFor(groupId, playerName, side, tankers)
    local existing = TankerControl.menus[groupId]
    if existing and existing.root then
        pcall(missionCommands.removeItemForGroup, groupId, existing.root)
    end
    local root = missionCommands.addSubMenuForGroup(groupId, TankerControl.config.root)
    TankerControl.menus[groupId] = {
        root = root, playerName = playerName,
        signature = TankerControl.signature(tankers),
    }

    if #tankers == 0 then
        missionCommands.addCommandForGroup(groupId, "(no tankers airborne)", root, function() end, {})
    end
    missionCommands.addCommandForGroup(groupId, "Racetrack help", root, function()
        say(groupId, "Place two F10 map markers: 'tanker:start' and 'tanker:end'. " ..
            "The nearest tanker flies a racetrack between them. Add a tanker name to " ..
            "both markers to pick one, e.g. 'tanker:start Texaco'.", 20)
    end, {})

    local function args(tanker, extra)
        local a = { group = tanker.group, groupId = groupId, playerName = playerName, side = side }
        for k, v in pairs(extra or {}) do a[k] = v end
        return a
    end

    for _, tanker in ipairs(tankers) do
        local menu = missionCommands.addSubMenuForGroup(groupId,
            string.format("%s (%s)", tanker.group, tanker.type), root)

        local altitude = missionCommands.addSubMenuForGroup(groupId, "Altitude", menu)
        for _, step in ipairs(TankerControl.config.steps) do
            missionCommands.addCommandForGroup(groupId, "+" .. commas(step) .. " ft", altitude,
                TankerControl.onStep, args(tanker, { what = "altitude", delta = step }))
        end
        for _, step in ipairs(TankerControl.config.steps) do
            missionCommands.addCommandForGroup(groupId, "-" .. commas(step) .. " ft", altitude,
                TankerControl.onStep, args(tanker, { what = "altitude", delta = -step }))
        end
        missionCommands.addCommandForGroup(groupId, "Match my altitude", altitude,
            TankerControl.onMatch, args(tanker, { what = "altitude" }))

        local velocity = missionCommands.addSubMenuForGroup(groupId, "Velocity", menu)
        for _, step in ipairs(TankerControl.config.steps) do
            missionCommands.addCommandForGroup(groupId, "+" .. commas(step) .. " kt", velocity,
                TankerControl.onStep, args(tanker, { what = "speed", delta = step }))
        end
        for _, step in ipairs(TankerControl.config.steps) do
            missionCommands.addCommandForGroup(groupId, "-" .. commas(step) .. " kt", velocity,
                TankerControl.onStep, args(tanker, { what = "speed", delta = -step }))
        end
        missionCommands.addCommandForGroup(groupId, "Match my speed", velocity,
            TankerControl.onMatch, args(tanker, { what = "speed" }))

        missionCommands.addCommandForGroup(groupId, "Reset", menu, TankerControl.onReset, args(tanker))
        missionCommands.addCommandForGroup(groupId, "Info", menu, TankerControl.onInfo, args(tanker))
    end
    return root
end

--- Every group with a human in it, by side. Scanned rather than event-driven:
--- on a dedicated server the birth event can arrive before the player name does.
function TankerControl.playerGroups()
    local out = {}
    pcall(function()
        for _, side in ipairs(SIDES) do
            for _, category in ipairs({ Group.Category.AIRPLANE, Group.Category.HELICOPTER }) do
                for _, group in pairs(coalition.getGroups(side, category) or {}) do
                    for _, unit in pairs(group:getUnits() or {}) do
                        local name = unit:isExist() and unit:getPlayerName() or nil
                        if name then
                            out[#out + 1] = { groupId = group:getID(), playerName = name, side = side }
                            break
                        end
                    end
                end
            end
        end
    end)
    return out
end

function TankerControl.sweep()
    protect("tanker sweep", function()
        local byside, seen = {}, {}
        for _, player in ipairs(TankerControl.playerGroups()) do
            seen[player.groupId] = true
            local tankers = byside[player.side]
            if not tankers then
                tankers = TankerControl.tankers(player.side)
                byside[player.side] = tankers
            end
            local menu = TankerControl.menus[player.groupId]
            if not menu or menu.signature ~= TankerControl.signature(tankers)
                or menu.playerName ~= player.playerName then
                protect("tanker menu build", TankerControl.buildFor,
                    player.groupId, player.playerName, player.side, tankers)
            end
        end
        for groupId in pairs(TankerControl.menus) do
            if not seen[groupId] then TankerControl.menus[groupId] = nil end
        end
        local alive = {}
        for _, tankers in pairs(byside) do
            for _, tanker in ipairs(tankers) do alive[tanker.group] = true end
        end
        for groupName in pairs(TankerControl.commanded) do
            if not alive[groupName] then TankerControl.commanded[groupName] = nil end
        end
        for groupName in pairs(TankerControl.racetracks) do
            if not alive[groupName] and next(byside) then TankerControl.racetracks[groupName] = nil end
        end
    end)
    return timer.getTime() + TankerControl.config.interval
end

world.addEventHandler(TankerControl.eventHandler)
timer.scheduleFunction(function(_, t) return TankerControl.sweep() end, nil, timer.getTime() + 15)
timer.scheduleFunction(function(_, t) return TankerControl.markPass() end, nil, timer.getTime() + 5)

log("loaded - F10 > %s, markers '%s' / '%s'", TankerControl.config.root,
    TankerControl.config.startTag, TankerControl.config.endTag)

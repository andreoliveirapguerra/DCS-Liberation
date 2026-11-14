--[[ Liberation API bridge

Gives a DCS Liberation mission the web API of the Super-DCS-Server backend:

  * live theater view   control points, front lines, the air picture and the
                        ground picture, pushed to the backend every few seconds
  * GCI                 the controller's BRAA / picture calls reach the cockpits
  * JTAC                9-lines, smoke / laser marks, and orders to friendly
                        ground groups placed from the website
  * action record       every player's kills, shots, hits, sorties, flight time
                        and how each sortie ended

It speaks the same line-delimited JSON protocol as DynCampaign's DynBridge
(docs/PROTOCOL.md in Super-DCS-Server): the mission opens its own TCP socket to
127.0.0.1:7788, the GameGUI hook (DynCampaignHook.lua) keeps supplying player
identities, and the backend relays those to us as `identify` messages.

Nothing here needs DynCampaign, Foothold or MOOSE. It needs the Liberation base
plugin (JSON, MIST) and LuaSocket, i.e. an unsanitized MissionScripting.lua --
the same prerequisite DynCampaign has.

Points, credits and ranks are deliberately not part of this: events are sent as
`lib_*` messages, which the backend only logs into the action record.
]]

LiberationAPI = LiberationAPI or {}
local API = LiberationAPI

API.version = "1.0.0"
API.host = API.host or "127.0.0.1"
API.port = API.port or 7788
API.pollInterval = 0.2
API.pingInterval = 15
API.reconnectInterval = 5
API.maxOutbox = 600
API.theatreInterval = 30
API.pictureInterval = 10
API.groundInterval = 30
API.landedSettleSeconds = 15

-- ===================================================================== options

local function option(name, default)
    local ok, value = pcall(function()
        return dcsLiberation.plugins.liberationapi[name]
    end)
    if ok and value ~= nil then return value end
    return default
end

API.options = {
    theatre = option("theatre", true),
    gci = option("gci", true),
    jtac = option("jtac", true),
    record = option("record", true),
    debug = option("debug", false),
}

local function log(fmt, ...)
    local ok, text = pcall(string.format, fmt, ...)
    env.info("[LiberationAPI] " .. (ok and text or tostring(fmt)))
end

local function warn(fmt, ...)
    local ok, text = pcall(string.format, fmt, ...)
    env.warning("[LiberationAPI] " .. (ok and text or tostring(fmt)))
end

local function dbg(fmt, ...)
    if API.options.debug then log(fmt, ...) end
end

--- Run fn, log any error, never propagate: a bug here must not stop the mission.
local function protect(what, fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then warn("%s failed: %s", what, tostring(err)) end
    return ok, err
end
API.protect = protect

-- =========================================================================== json

local function jsonEncode(value)
    return (json or JSON):encode(value)
end

local function jsonDecode(text)
    local ok, result = pcall(function() return (json or JSON):decode(text) end)
    if ok then return result end
    return nil
end

API.jsonEncode = jsonEncode
API.jsonDecode = jsonDecode

-- ========================================================================= bridge

API.outbox = {}
API.handlers = {}
API.ucidByName = {}
API.nameByUcid = {}
API.sock = nil
API.recvBuffer = ""
API.lastPing = -math.huge
API.lastConnectAttempt = -math.huge
API.connectFailures = 0

local socketOk, socketLib = pcall(function()
    if lfs and lfs.currentdir then
        package.path = package.path .. ";" .. lfs.currentdir() .. "/LuaSocket/?.lua"
        package.cpath = package.cpath .. ";" .. lfs.currentdir() .. "/LuaSocket/?.dll"
    end
    return require("socket")
end)
API.socketAvailable = socketOk and socketLib ~= nil

function API.on(msgType, handler)
    API.handlers[msgType] = API.handlers[msgType] or {}
    table.insert(API.handlers[msgType], handler)
end

function API.send(msg)
    local ok, line = pcall(jsonEncode, msg)
    if not ok or not line then
        warn("cannot encode a %s message: %s", tostring(msg.type), tostring(line))
        return
    end
    API.outbox[#API.outbox + 1] = line
    if #API.outbox > API.maxOutbox then table.remove(API.outbox, 1) end
end

function API.identify(ucid, name)
    for knownName, knownUcid in pairs(API.ucidByName) do
        if knownUcid == ucid and knownName ~= name then
            API.ucidByName[knownName] = nil
        end
    end
    API.ucidByName[name] = ucid
    API.nameByUcid[ucid] = name
end

function API.receive(line)
    local msg = jsonDecode(line)
    if type(msg) ~= "table" or not msg.type then return end
    for _, handler in ipairs(API.handlers[msg.type] or {}) do
        protect("handler " .. msg.type, handler, msg)
    end
end

function API.connect()
    if not API.socketAvailable or API.sock then return end
    local now = timer.getTime()
    if now - API.lastConnectAttempt < API.reconnectInterval then return end
    API.lastConnectAttempt = now

    local created, sock = pcall(function() return socketLib.tcp() end)
    if not created or not sock then
        warn("socket.tcp() failed: %s", tostring(sock))
        return
    end
    sock:settimeout(0.05)
    local connected, err = sock:connect(API.host, API.port)
    if not connected then
        pcall(function() sock:close() end)
        API.connectFailures = API.connectFailures + 1
        if API.connectFailures == 1 or API.connectFailures % 12 == 0 then
            warn("connect to %s:%d failed (%s), attempt %d",
                API.host, API.port, tostring(err), API.connectFailures)
        end
        return
    end
    API.connectFailures = 0
    sock:settimeout(0)
    pcall(function() sock:setoption("tcp-nodelay", true) end)
    API.sock = sock
    API.recvBuffer = ""
    log("connected to backend %s:%d", API.host, API.port)
    API.send({ type = "mission_hello", version = API.version, engine = "liberation" })
    API.sendTheatre(true)
end

function API.disconnect(reason)
    if API.sock then
        pcall(function() API.sock:close() end)
        log("backend disconnected (%s)", tostring(reason))
    end
    API.sock = nil
    API.recvBuffer = ""
end

local function flushOutbox()
    if not API.sock then return end
    while #API.outbox > 0 do
        local line = table.remove(API.outbox, 1)
        local sent, err = API.sock:send(line .. "\n")
        if not sent and err ~= "timeout" then
            table.insert(API.outbox, 1, line)
            API.disconnect(err)
            return
        end
    end
end

local function drainSocket()
    if not API.sock then return end
    local closed = false
    while true do
        local chunk, err, partial = API.sock:receive(8192)
        local data = chunk or partial
        if data and #data > 0 then API.recvBuffer = API.recvBuffer .. data end
        if err == "closed" then closed = true break end
        if not chunk and (not data or #data == 0) then break end
    end
    while true do
        local newline = API.recvBuffer:find("\n", 1, true)
        if not newline then break end
        local line = API.recvBuffer:sub(1, newline - 1)
        API.recvBuffer = API.recvBuffer:sub(newline + 1)
        if #line > 0 then API.receive(line) end
    end
    if closed then API.disconnect("closed by backend") end
end

function API.tick()
    protect("bridge tick", function()
        if not API.sock then
            API.connect()
        else
            local now = timer.getTime()
            if now - API.lastPing >= API.pingInterval then
                API.lastPing = now
                API.send({ type = "mission_ping" })
            end
            flushOutbox()
            drainSocket()
        end
    end)
    return timer.getTime() + API.pollInterval
end

API.on("identify", function(msg)
    if msg.ucid and msg.name then
        API.identify(msg.ucid, msg.name)
        dbg("identified %s", tostring(msg.name))
    end
end)

-- ======================================================================== helpers

local SIDE_NAME = { [1] = "red", [2] = "blue" }

--- The player's group, by pilot name (blue and red).
local function playerUnitByName(name)
    if not name or name == "" then return nil end
    for _, side in ipairs({ coalition.side.BLUE, coalition.side.RED }) do
        local ok, units = pcall(function() return coalition.getPlayers(side) end)
        if ok and units then
            for _, unit in pairs(units) do
                local okName, playerName = pcall(function() return unit:getPlayerName() end)
                if okName and playerName == name then return unit end
            end
        end
    end
    return nil
end

--- Put text in front of one player by name. Returns whether anybody saw it.
local function tellPlayer(name, text, seconds)
    local unit = playerUnitByName(name)
    if not unit then return false end
    local shown = false
    protect("tell player", function()
        trigger.action.outTextForGroup(unit:getGroup():getID(), text, seconds or 15)
        shown = true
    end)
    return shown
end
API.tellPlayer = tellPlayer

local function tellSide(side, text, seconds)
    protect("tell side", function() trigger.action.outTextForCoalition(side, text, seconds or 15) end)
end

--- Backend reward categories for a DCS unit, the same ones DynCamp reports.
local function categorise(unit)
    local ok, desc = pcall(function() return unit:getDesc() end)
    if not ok or not desc or not desc.attributes then return "unknown" end
    local a = desc.attributes
    if a["SAM SR"] or a["SAM TR"] then return "sam_radar" end
    if a["LR SAM"] then return "sam_long" end
    if a["MR SAM"] then return "sam_medium" end
    if a["SR SAM"] or a["SAM LL"] then return "sam_shorad" end
    if a["AAA"] then return "aaa" end
    if a["Tanks"] then return "tank" end
    if a["IFV"] then return "ifv" end
    if a["APC"] then return "apc" end
    if a["Artillery"] or a["MLRS"] then return "artillery" end
    if a["Infantry"] then return "infantry" end
    if a["Trucks"] or a["Unarmed vehicles"] then return "truck" end
    if a["Ships"] then return "ship" end
    if a["Helicopters"] then return "helicopter" end
    if a["Planes"] or a["Air"] then return "aircraft" end
    if a["Buildings"] or a["Fortifications"] then return "structure" end
    return "unknown"
end
API.categorise = categorise

local AIR_CATEGORIES = { aircraft = true, helicopter = true }
local function isAirCategory(category) return AIR_CATEGORIES[category] == true end

local function toLatLon(point)
    local lat, lon
    pcall(function() lat, lon = coord.LOtoLL(point) end)
    return lat, lon
end

-- ====================================================================== theatre

--- The campaign map, exported by Liberation at mission generation.
local function readControlPoints()
    local list = {}
    local data = dcsLiberation and dcsLiberation.ControlPoints
    if type(data) ~= "table" then return list end
    for _, cp in ipairs(data) do
        local x, z = tonumber(cp.positionX), tonumber(cp.positionY)
        if x and z then
            local lat, lon = toLatLon({ x = x, y = 0, z = z })
            list[#list + 1] = {
                id = tostring(cp.id),
                name = tostring(cp.name or cp.id),
                side = cp.side == "blue" and "blue" or "red",
                kind = cp.kind,
                x = x, z = z, lat = lat, lon = lon,
                radius = 3000,
                units_total = tonumber(cp.objectsTotal) or 0,
                units_alive = tonumber(cp.objectsAlive) or 0,
                helipads = tonumber(cp.helipads) or 0,
                player_built = cp.playerBuilt == "true",
            }
        end
    end
    return list
end

local function readFrontLines()
    local list = {}
    local data = dcsLiberation and dcsLiberation.FrontLines
    if type(data) ~= "table" then return list end
    for _, fl in ipairs(data) do
        local points = {}
        for _, text in ipairs(fl.points or {}) do
            local x, z = tostring(text):match("^(-?[%d%.eE+-]+),(-?[%d%.eE+-]+)$")
            x, z = tonumber(x), tonumber(z)
            if x and z then
                local lat, lon = toLatLon({ x = x, y = 0, z = z })
                points[#points + 1] = { x = x, z = z, lat = lat, lon = lon }
            end
        end
        list[#list + 1] = { blue = tostring(fl.blue), red = tostring(fl.red), points = points }
    end
    return list
end

local function theatreName()
    local name
    pcall(function() name = env.mission.theatre end)
    return name or "unknown"
end

function API.sendTheatre(force)
    if not API.options.theatre then return end
    local zones = readControlPoints()
    local fronts = readFrontLines()
    local links = {}
    for _, fl in ipairs(fronts) do links[#links + 1] = { fl.blue, fl.red } end
    local bulls
    protect("bullseye", function()
        local b = env.mission.coalition.blue.bullseye
        if b then bulls = { x = b.x, z = b.y } end
    end)
    API.send({
        type = "liberation_state",
        engine = "liberation",
        theatre = theatreName(),
        zones = zones,
        links = links,
        front_lines = fronts,
        bullseye = bulls,
        missions = {},
        players = {},
        funds = {},
    })
end

-- ==================================================================== air picture

local RWR_CODES = {
    ["MiG-29S"] = "29", ["MiG-29A"] = "29", ["MiG-29G"] = "29", ["Su-27"] = "27",
    ["Su-33"] = "27", ["Su-30"] = "30", ["Su-35S"] = "35", ["Su-30SM"] = "30",
    ["MiG-31"] = "31", ["MiG-25PD"] = "25", ["MiG-21Bis"] = "21", ["MiG-23MLD"] = "23",
    ["F-14B"] = "14", ["F-14A-135-GR"] = "14", ["F-15C"] = "15", ["F-15ESE"] = "15E",
    ["F-16C_50"] = "16", ["FA-18C_hornet"] = "18", ["F-4E-45MC"] = "4", ["JF-17"] = "17",
    ["A-50"] = "A50", ["E-3A"] = "E3", ["E-2C"] = "E2",
}

local function rwrCode(typeName) return RWR_CODES[typeName] or "" end

function API.airPicture()
    local aircraft = {}
    for side, name in pairs({ [coalition.side.RED] = "red", [coalition.side.BLUE] = "blue" }) do
        for _, category in ipairs({ Group.Category.AIRPLANE, Group.Category.HELICOPTER }) do
            local okG, groups = pcall(function() return coalition.getGroups(side, category) end)
            for _, group in pairs(okG and groups or {}) do
                local okU, units = pcall(function() return group:getUnits() end)
                for _, unit in pairs(okU and units or {}) do
                    protect("air picture unit", function()
                        if not unit:isExist() or not unit:inAir() then return end
                        local point = unit:getPoint()
                        local heading = 0
                        local position = unit:getPosition()
                        if position and position.x then
                            heading = math.deg(math.atan2(position.x.z, position.x.x)) % 360
                        end
                        local v = unit:getVelocity() or { x = 0, y = 0, z = 0 }
                        local lat, lon = toLatLon(point)
                        local typeName = unit:getTypeName() or "?"
                        aircraft[#aircraft + 1] = {
                            side = name,
                            type = typeName,
                            rwr = rwrCode(typeName),
                            player = unit.getPlayerName and unit:getPlayerName() or nil,
                            x = point.x, z = point.z, lat = lat, lon = lon,
                            heading = math.floor(heading + 0.5),
                            speed = math.floor(math.sqrt(v.x ^ 2 + v.y ^ 2 + v.z ^ 2) + 0.5),
                            alt = math.floor(point.y + 0.5),
                        }
                    end)
                end
            end
        end
    end
    return aircraft
end

--- One entry per ground group: the scope's targets (red) and friendlies (blue).
function API.groundPicture()
    local list = {}
    for _, side in ipairs({ 1, 2 }) do
        local okG, groups = pcall(function() return coalition.getGroups(side, Group.Category.GROUND) end)
        for _, group in pairs(okG and groups or {}) do
            protect("ground picture group", function()
                local units = group:getUnits() or {}
                local lead, alive = nil, 0
                for _, unit in pairs(units) do
                    if unit:isExist() and unit:getLife() > 0 then
                        alive = alive + 1
                        lead = lead or unit
                    end
                end
                if not lead then return end
                local point = lead:getPoint()
                local elev
                pcall(function() elev = land.getHeight({ x = point.x, y = point.z }) end)
                list[#list + 1] = {
                    name = group:getName(),
                    type = lead:getTypeName(),
                    side = side,
                    count = alive,
                    x = point.x, z = point.z,
                    elev = elev and math.floor(elev + 0.5) or nil,
                }
            end)
        end
    end
    table.sort(list, function(a, b) return a.name < b.name end)
    return list
end

function API.reportPicture()
    if not (API.options.gci or API.options.jtac or API.options.theatre) then
        return timer.getTime() + API.pictureInterval
    end
    protect("report picture", function()
        local bulls
        pcall(function()
            local b = env.mission.coalition.blue.bullseye
            if b then bulls = { x = b.x, z = b.y } end
        end)
        local now = timer.getTime()
        local ground
        if API.options.jtac and (not API.lastGroundAt or now - API.lastGroundAt >= API.groundInterval) then
            ground = API.groundPicture()
            API.lastGroundAt = now
        end
        API.send({ type = "air_picture", aircraft = API.airPicture(), bullseye = bulls, ground = ground })
    end)
    return timer.getTime() + API.pictureInterval
end

function API.reportTheatre()
    protect("report theatre", function() API.sendTheatre(false) end)
    return timer.getTime() + API.theatreInterval
end

-- ============================================================================= GCI

API.saidCalls = {}

--- The on-screen half of a GCI call, over the named pilot's cockpit. The chat half
--- is delivered by the GameGUI hook.
API.on("gci_screen", function(msg)
    if not API.options.gci then return end
    local id = tostring(msg.call_id or "")
    if id ~= "" then
        if API.saidCalls[id] then return end
        API.saidCalls[id] = timer.getTime()
    end
    local text = tostring(msg.text or "")
    if text == "" then return end
    if not tellPlayer(msg.player, text, 20) then
        dbg("gci: %s is not in a cockpit - chat only", tostring(msg.player))
    end
end)

API.on("gci_sunrise", function(msg)
    if not API.options.gci then return end
    local text = tostring(msg.text or "")
    if text == "" then return end
    tellSide(coalition.side.BLUE, text, 25)
end)

API.on("notify", function(msg)
    local text = tostring(msg.text or "")
    if text == "" then return end
    local name = msg.ucid and API.nameByUcid[msg.ucid]
    if name then
        tellPlayer(name, text, 15)
    elseif not msg.ucid then
        tellSide(coalition.side.BLUE, text, 15)
    end
end)

-- ============================================================================ JTAC

local SMOKE_COLORS = {
    green = trigger and trigger.smokeColor and trigger.smokeColor.Green,
    red = trigger and trigger.smokeColor and trigger.smokeColor.Red,
    white = trigger and trigger.smokeColor and trigger.smokeColor.White,
    orange = trigger and trigger.smokeColor and trigger.smokeColor.Orange,
    blue = trigger and trigger.smokeColor and trigger.smokeColor.Blue,
}

API.liveMarks = {}
API.jtacConfig = {
    droneType = "MQ-9 Reaper",
    droneAltM = 4500,
    durationS = 600,
    maxLive = 4,
}

local function groundHeight(x, z)
    local height = 0
    pcall(function() height = land.getHeight({ x = x, y = z }) or 0 end)
    return height
end

local function blueCountryId()
    local id
    pcall(function()
        local countries = coalition.getCountries(coalition.side.BLUE)
        if countries then id = countries[1] or select(2, next(countries)) end
    end)
    return id or (country and country.id and country.id.USA) or 2
end

local function clearMark(key)
    local live = API.liveMarks[key]
    if not live then return false end
    live.cancelled = true
    API.liveMarks[key] = nil
    pcall(function() live.spot:destroy() end)
    pcall(function() live.group:destroy() end)
    return true
end

local function liveMarkCount()
    local n = 0
    for _ in pairs(API.liveMarks) do n = n + 1 end
    return n
end

--- A drone, orbiting above a point, to carry a laser: a spot needs a source object.
local function spawnDrone(x, y, z, name)
    local cfg = API.jtacConfig
    local data = {
        visible = false,
        taskSelected = true,
        task = "CAS",
        uncontrolled = false,
        hidden = false,
        route = {
            points = {
                [1] = {
                    x = x, y = z, alt = y, alt_type = "BARO", speed = 60,
                    type = "Turning Point", action = "Turning Point",
                    task = {
                        id = "ComboTask",
                        params = { tasks = { [1] = {
                            number = 1, enabled = true, auto = false,
                            id = "Orbit",
                            params = { pattern = "Circle", point = { x = x, y = z },
                                       speed = 60, altitude = y },
                        } } },
                    },
                },
            },
        },
        units = {
            [1] = {
                type = cfg.droneType, name = name .. " unit", x = x, y = z, alt = y,
                alt_type = "BARO", speed = 60, heading = 0, skill = "High",
                payload = { pylons = {}, fuel = 1300, flare = 0, chaff = 0, gun = 100 },
            },
        },
        name = name, x = x, y = z,
    }
    local group = coalition.addGroup(blueCountryId(), Group.Category.AIRPLANE, data)
    if not group then return nil end
    pcall(function()
        local controller = group:getController()
        controller:setCommand({ id = "SetImmortal", params = { value = true } })
        controller:setCommand({ id = "SetInvisible", params = { value = true } })
    end)
    return group
end

--- Make the mark the 9-line promised. Returns true, or false and a reason.
function API.markPoint(opts)
    local mark = tostring(opts.mark or "none"):lower()
    if mark == "none" or mark == "" then return false, "no mark asked for" end
    local x, z = tonumber(opts.x), tonumber(opts.z)
    if not x or not z then return false, "no target point" end
    local ground = groundHeight(x, z)
    local point = { x = x, y = ground, z = z }

    if mark == "smoke" then
        local color = SMOKE_COLORS[tostring(opts.smoke or "red"):lower()] or SMOKE_COLORS.red
        local ok, err = pcall(function() trigger.action.smoke(point, color) end)
        if not ok then return false, tostring(err) end
        return true
    end

    if mark ~= "laser" and mark ~= "ir" then return false, "no such mark" end
    local cfg = API.jtacConfig
    local key = tostring(opts.key or string.format("%.0f/%.0f", x, z))
    local replaced = clearMark(key)
    if not replaced and liveMarkCount() >= cfg.maxLive then
        return false, string.format("%d marks are already up", cfg.maxLive)
    end

    local group = nil
    local okSpawn, errSpawn = pcall(function()
        group = spawnDrone(x, ground + cfg.droneAltM, z,
            string.format("LibAPI mark %d", math.floor(timer.getTime() * 10)))
    end)
    if not okSpawn or not group then
        return false, "no drone could be put over the target"
    end
    local unit
    pcall(function() unit = group:getUnit(1) end)
    if not unit then
        pcall(function() group:destroy() end)
        return false, "the drone did not survive its spawn"
    end

    local code = math.floor(tonumber(opts.laser) or 1688)
    local okSpot, spot = pcall(function()
        if mark == "ir" then
            return Spot.createInfraRed(unit, { x = 0, y = 2, z = 0 }, point)
        end
        return Spot.createLaser(unit, { x = 0, y = 2, z = 0 }, point, code)
    end)
    if not okSpot or not spot then
        pcall(function() group:destroy() end)
        return false, (mark == "ir") and "IR pointer could not be created"
            or "laser could not be created"
    end

    local live = { spot = spot, group = group, cancelled = false, key = key }
    API.liveMarks[key] = live
    timer.scheduleFunction(function()
        if live.cancelled then return nil end
        API.liveMarks[key] = nil
        live.cancelled = true
        pcall(function() spot:destroy() end)
        pcall(function() group:destroy() end)
        tellPlayer(opts.player, (mark == "ir") and "JTAC: IR pointer off." or "JTAC: laser off.", 10)
    end, nil, timer.getTime() + cfg.durationS)

    tellPlayer(opts.player, (mark == "ir")
        and string.format("JTAC: IR pointer on the target, %d minutes.", math.floor(cfg.durationS / 60))
        or string.format("JTAC: lasing the target, code %d, %d minutes.", code, math.floor(cfg.durationS / 60)), 15)
    return true
end

API.on("jtac_mark", function(msg)
    if not API.options.jtac then return end
    local ok, reason = API.markPoint({
        mark = msg.mark, x = msg.x, z = msg.z,
        smoke = msg.smoke, laser = msg.laser, player = msg.player,
    })
    if ok then return end
    warn("jtac mark (%s) failed: %s", tostring(msg.mark), tostring(reason))
    tellPlayer(msg.player, string.format("JTAC: disregard line 7, no mark on target - %s.", tostring(reason)), 15)
end)

--- A friendly ground group by name.
local function friendlyGroup(name)
    local group
    pcall(function() group = Group.getByName(name) end)
    if group and group:isExist() and group:getCoalition() == coalition.side.BLUE then
        return group
    end
    return nil
end

local function routeGroupTo(group, x, z)
    local lead
    for _, unit in pairs(group:getUnits() or {}) do
        if unit:isExist() then lead = unit break end
    end
    if not lead then return false end
    local from = lead:getPoint()
    local route = { points = {
        [1] = { x = from.x, y = from.z, type = "Turning Point", action = "Off Road", speed = 8,
                task = { id = "ComboTask", params = { tasks = {} } } },
        [2] = { x = x, y = z, type = "Turning Point", action = "Off Road", speed = 8,
                task = { id = "ComboTask", params = { tasks = {} } } },
    } }
    group:getController():setTask({ id = "Mission", params = { route = route } })
    return true
end

--- Where an order's point is, from DCS x/z or a lat/lon the map was clicked at.
local function orderPoint(msg)
    local x, z = tonumber(msg.x), tonumber(msg.z)
    if x and z then return x, z end
    local lat, lon = tonumber(msg.lat), tonumber(msg.lon)
    if lat and lon then
        local ok, point = pcall(function() return coord.LLtoLO(lat, lon) end)
        if ok and point then return point.x, point.z end
    end
    return nil
end

API.on("jtac_move", function(msg)
    if not API.options.jtac then return end
    local group = friendlyGroup(tostring(msg.group or ""))
    local x, z = orderPoint(msg)
    if not group or not x then
        warn("jtac_move: group %s or point missing", tostring(msg.group))
        return
    end
    protect("jtac move", routeGroupTo, group, x, z)
end)

API.on("jtac_attack", function(msg)
    if not API.options.jtac then return end
    local group = friendlyGroup(tostring(msg.group or ""))
    if not group then
        warn("jtac_attack: no friendly group %s", tostring(msg.group))
        return
    end
    local enemy
    pcall(function() enemy = Group.getByName(tostring(msg.target or "")) end)
    protect("jtac attack", function()
        if enemy and enemy:isExist() then
            group:getController():setTask({
                id = "AttackGroup",
                params = { groupId = enemy:getID(), expend = "Auto", weaponType = 1073741822,
                           directionEnabled = false, attackQtyLimit = false, groupAttack = true },
            })
        elseif tonumber(msg.x) and tonumber(msg.z) then
            -- The group moved or died since the scope was drawn: take the fight to where it was.
            routeGroupTo(group, tonumber(msg.x), tonumber(msg.z))
        end
    end)
end)

-- ================================================================== action record

--[[ Per-pilot action record.

Everything here is observation: the mission watches the DCS world events of the
player slots and reports them as `lib_event` messages. The backend decides what
they add up to. The mission keeps just enough state per sortie to report how it
ended and how long it lasted.
]]

API.sorties = {}      -- unit name -> open sortie
API.weaponHit = {}    -- weapon id -> true (one hit counted per weapon)

local function playerOf(unit)
    local name
    pcall(function() name = unit:getPlayerName() end)
    if name and name ~= "" then return name end
    return nil
end

local function pilotInfo(name)
    return { name = name, ucid = API.ucidByName[name] }
end

local function sendRecord(event, sortie, fields)
    local msg = {
        type = "lib_event",
        event = event,
        name = sortie.name,
        ucid = API.ucidByName[sortie.name] or sortie.ucid,
        airframe = sortie.airframe,
        sortie_id = sortie.id,
        t = timer.getAbsTime(),
    }
    for key, value in pairs(fields or {}) do msg[key] = value end
    API.send(msg)
end

local nextSortieId = 0

local function openSortie(unit, name, reason)
    local unitName = unit:getName()
    if API.sorties[unitName] then return API.sorties[unitName] end
    nextSortieId = nextSortieId + 1
    local sortie = {
        id = string.format("%d-%d", math.floor(timer.getAbsTime()), nextSortieId),
        unitName = unitName,
        name = name,
        airframe = unit:getTypeName(),
        side = SIDE_NAME[unit:getCoalition()] or "blue",
        startedAt = timer.getTime(),
        ejected = false,
        landedAt = nil,
        kills = 0, groundKills = 0, shots = 0, hits = 0,
    }
    API.sorties[unitName] = sortie
    sendRecord("sortie_start", sortie, { reason = reason, side = sortie.side })
    return sortie
end

local function closeSortie(unitName, outcome, extra)
    local sortie = API.sorties[unitName]
    if not sortie then return end
    API.sorties[unitName] = nil
    local fields = {
        outcome = outcome,
        duration = math.floor(timer.getTime() - sortie.startedAt),
        kills = sortie.kills, ground_kills = sortie.groundKills,
        shots = sortie.shots, hits = sortie.hits,
        ejected = sortie.ejected,
    }
    for key, value in pairs(extra or {}) do fields[key] = value end
    sendRecord("sortie_end", sortie, fields)
end

--- The sortie a player's unit belongs to, opening one if the unit is flying.
local function sortieOf(unit)
    if not unit then return nil end
    local name = playerOf(unit)
    if not name then return nil end
    local sortie = API.sorties[unit:getName()]
    if not sortie then
        local inAir = false
        pcall(function() inAir = unit:inAir() end)
        if inAir then sortie = openSortie(unit, name, "airborne") end
    end
    return sortie
end

local function weaponId(weapon)
    if not weapon then return nil end
    local id
    pcall(function() id = weapon.id_ end)
    return id or tostring(weapon)
end

local handler = {}

function handler:onEvent(event)
    if not API.options.record then return end
    protect("world event " .. tostring(event.id), function() API.onWorldEvent(event) end)
end

function API.onWorldEvent(event)
    local id = event.id
    local E = world.event
    local unit = event.initiator

    if id == E.S_EVENT_TAKEOFF then
        local name = unit and playerOf(unit)
        if name then
            local existing = API.sorties[unit:getName()]
            if existing then existing.landedAt = nil else openSortie(unit, name, "takeoff") end
        end

    elseif id == E.S_EVENT_BIRTH then
        local name = unit and playerOf(unit)
        if name then
            local inAir = false
            pcall(function() inAir = unit:inAir() end)
            if inAir then openSortie(unit, name, "airborne") end
        end

    elseif id == E.S_EVENT_LAND or id == E.S_EVENT_RUNWAY_TOUCH then
        local sortie = unit and API.sorties[unit:getName()]
        if sortie and not sortie.landedAt then sortie.landedAt = timer.getTime() end

    elseif id == E.S_EVENT_SHOT then
        local sortie = sortieOf(unit)
        if sortie then
            sortie.shots = sortie.shots + 1
            local weaponName
            pcall(function() weaponName = event.weapon:getTypeName() end)
            sendRecord("shot", sortie, { weapon = weaponName })
        end

    elseif id == E.S_EVENT_HIT then
        local sortie = sortieOf(unit)
        if sortie and event.weapon then
            local wid = weaponId(event.weapon)
            if wid and not API.weaponHit[wid] then
                API.weaponHit[wid] = true
                sortie.hits = sortie.hits + 1
                local weaponName, targetType
                pcall(function() weaponName = event.weapon:getTypeName() end)
                pcall(function() targetType = event.target:getTypeName() end)
                sendRecord("hit", sortie, { weapon = weaponName, target = targetType })
            end
        end

    elseif id == E.S_EVENT_KILL then
        local sortie = sortieOf(unit)
        local target = event.target
        if sortie and target then
            local category = categorise(target)
            local targetSide
            pcall(function() targetSide = target:getCoalition() end)
            local friendly = targetSide ~= nil and targetSide == unit:getCoalition()
            local targetType
            pcall(function() targetType = target:getTypeName() end)
            local targetIsPlayer = false
            pcall(function() targetIsPlayer = target:getPlayerName() ~= nil end)
            if not friendly then
                sortie.kills = sortie.kills + 1
                if not isAirCategory(category) then sortie.groundKills = sortie.groundKills + 1 end
            end
            local weaponName
            pcall(function() weaponName = event.weapon_name or (event.weapon and event.weapon:getTypeName()) end)
            sendRecord("kill", sortie, {
                category = category, unit_type = targetType, friendly = friendly,
                ground = not isAirCategory(category), pvp = targetIsPlayer, weapon = weaponName,
            })
        end

    elseif id == E.S_EVENT_EJECTION then
        local sortie = unit and API.sorties[unit:getName()]
        if sortie then
            sortie.ejected = true
            sendRecord("eject", sortie, {})
        end

    elseif id == E.S_EVENT_CRASH or id == E.S_EVENT_DEAD or id == E.S_EVENT_UNIT_LOST then
        local sortie = unit and API.sorties[unit:getName()]
        if sortie then
            -- Ejected pilots lose the jet, not the sortie: the pilot lives unless
            -- a pilot-dead event follows.
            closeSortie(unit:getName(), sortie.ejected and "ejected" or "died", { cause = "crash" })
        end

    elseif id == E.S_EVENT_PILOT_DEAD then
        local sortie = unit and API.sorties[unit:getName()]
        if sortie then closeSortie(unit:getName(), "died", { cause = "pilot_dead" }) end

    elseif id == E.S_EVENT_PLAYER_LEAVE_UNIT or id == E.S_EVENT_ENGINE_SHUTDOWN then
        local sortie = unit and API.sorties[unit:getName()]
        if sortie then
            local inAir = false
            pcall(function() inAir = unit:inAir() end)
            if id == E.S_EVENT_ENGINE_SHUTDOWN and not inAir then
                closeSortie(unit:getName(), "landed", {})
            elseif id == E.S_EVENT_PLAYER_LEAVE_UNIT then
                closeSortie(unit:getName(), inAir and "left" or "landed", {})
            end
        end
    end
end

--- Settle a landing once the aircraft has stopped: a touch-and-go is not the
--- end of a sortie.
function API.settleLandings()
    protect("settle landings", function()
        local now = timer.getTime()
        for unitName, sortie in pairs(API.sorties) do
            if sortie.landedAt and now - sortie.landedAt >= API.landedSettleSeconds then
                local unit
                pcall(function() unit = Unit.getByName(unitName) end)
                if not unit or not unit:isExist() then
                    -- Gone without a death event: treat as the pilot leaving.
                    closeSortie(unitName, "left", {})
                elseif unit:inAir() then
                    sortie.landedAt = nil
                else
                    local v = unit:getVelocity() or { x = 0, y = 0, z = 0 }
                    local speed = math.sqrt(v.x ^ 2 + v.y ^ 2 + v.z ^ 2)
                    if speed < 1.0 then closeSortie(unitName, "landed", {}) end
                end
            end
        end
    end)
    return timer.getTime() + 5
end

-- ========================================================================== start

function API.start()
    if API.started then return end
    if not API.socketAvailable then
        warn("LuaSocket is not available in the mission environment (%s). "
            .. "MissionScripting.lua is probably sanitized: the web API cannot connect.",
            tostring(socketLib))
        return
    end
    API.started = true
    world.addEventHandler(handler)
    timer.scheduleFunction(API.tick, nil, timer.getTime() + 1)
    timer.scheduleFunction(API.reportPicture, nil, timer.getTime() + 5)
    timer.scheduleFunction(API.reportTheatre, nil, timer.getTime() + 10)
    timer.scheduleFunction(API.settleLandings, nil, timer.getTime() + 5)
    log("started v%s -> %s:%d (theatre=%s gci=%s jtac=%s record=%s)", API.version, API.host, API.port,
        tostring(API.options.theatre), tostring(API.options.gci),
        tostring(API.options.jtac), tostring(API.options.record))
end

protect("start", API.start)

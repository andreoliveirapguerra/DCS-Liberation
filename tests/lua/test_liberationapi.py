"""Runs resources/plugins/liberationapi/liberationapi.lua against a fake DCS.

The plugin is Lua that only ever runs inside DCS, so this builds just enough of
the mission scripting API (timer, world, coalition, units, a LuaSocket) in a
Lua 5.1 VM (the version DCS embeds) to drive its behaviour and check the
messages it puts on the wire.
"""

import json
from pathlib import Path

import pytest

lupa = pytest.importorskip("lupa")

PLUGIN = Path("resources/plugins/liberationapi/liberationapi.lua")
JSON_LIB = Path("resources/plugins/base/json.lua")

HARNESS = r"""
local H = {}
H.now = 0
H.abs = 28800
H.scheduled = {}
H.sent = {}
H.toReceive = {}
H.smoked = {}
H.texts = {}
H.tasks = {}
H.players = {}
H.groups = {}
H.units = {}

local function mkpoint(x, y, z) return { x = x, y = y, z = z } end

env = { mission = { theatre = "Caucasus", coalition = { blue = { bullseye = { x = 100, y = 200 } } } },
        info = function() end, warning = function() end, error = function() end }
timer = {
    getTime = function() return H.now end,
    getAbsTime = function() return H.abs + H.now end,
    scheduleFunction = function(fn, arg, t) table.insert(H.scheduled, { fn = fn, arg = arg, t = t }) return #H.scheduled end,
}
land = { getHeight = function() return 10 end }
coord = { LOtoLL = function(p) return 42 + p.x / 1e6, 41 + p.z / 1e6, 0 end,
          LLtoLO = function(lat, lon) return mkpoint((lat - 42) * 1e6, 0, (lon - 41) * 1e6) end }
trigger = {
    smokeColor = { Green = 0, Red = 1, White = 2, Orange = 3, Blue = 4 },
    action = {
        smoke = function(p, c) table.insert(H.smoked, { p = p, c = c }) end,
        outTextForGroup = function(id, text) table.insert(H.texts, { group = id, text = text }) end,
        outTextForCoalition = function(side, text) table.insert(H.texts, { side = side, text = text }) end,
    },
}
coalition = {
    side = { NEUTRAL = 0, RED = 1, BLUE = 2 },
    getPlayers = function(side)
        local out = {}
        for _, u in pairs(H.players) do if u.side == side then table.insert(out, u) end end
        return out
    end,
    getGroups = function(side, cat)
        local out = {}
        for _, g in pairs(H.groups) do if g.side == side and g.category == cat then table.insert(out, g) end end
        return out
    end,
    getCountries = function() return { 2 } end,
    addGroup = function() return nil end,
}
Group = { Category = { AIRPLANE = 0, HELICOPTER = 1, GROUND = 2, SHIP = 3 },
          getByName = function(n) return H.groups[n] end }
Unit = { getByName = function(n) return H.units[n] end }
Spot = {}
country = { id = { USA = 2 } }
world = { event = { S_EVENT_SHOT = 1, S_EVENT_HIT = 2, S_EVENT_TAKEOFF = 3, S_EVENT_LAND = 4, S_EVENT_CRASH = 5,
                    S_EVENT_EJECTION = 6, S_EVENT_DEAD = 8, S_EVENT_PILOT_DEAD = 9, S_EVENT_BIRTH = 15,
                    S_EVENT_ENGINE_SHUTDOWN = 19, S_EVENT_PLAYER_LEAVE_UNIT = 20, S_EVENT_KILL = 28,
                    S_EVENT_UNIT_LOST = 30, S_EVENT_RUNWAY_TOUCH = 56 },
          addEventHandler = function(h) H.eventHandler = h end }

local fakeSocket = { tcp = function()
    local s = {}
    function s:settimeout() end
    function s:setoption() end
    function s:connect() return 1 end
    function s:send(line) table.insert(H.sent, (line:gsub("\n$", ""))) return #line end
    function s:receive()
        if #H.toReceive > 0 then return table.remove(H.toReceive, 1) .. "\n" end
        return nil, "timeout", ""
    end
    function s:close() end
    return s
end }
package.preload.socket = function() return fakeSocket end

function H.unit(name, opts)
    local u = { _name = name, _inAir = opts.inAir or false, _player = opts.player, _type = opts.type or "F-16C_50",
                side = opts.side or 2, _attr = opts.attr or {}, _v = opts.v or { x = 0, y = 0, z = 0 },
                _alive = true, _point = opts.point or mkpoint(1000, 100, 2000) }
    function u:getName() return self._name end
    function u:getPlayerName() return self._player end
    function u:getTypeName() return self._type end
    function u:getCoalition() return self.side end
    function u:inAir() return self._inAir end
    function u:isExist() return self._alive end
    function u:getLife() return 1 end
    function u:getPoint() return self._point end
    function u:getPosition() return { x = { x = 1, z = 0 } } end
    function u:getVelocity() return self._v end
    function u:getDesc() return { attributes = self._attr } end
    function u:getGroup() return { getID = function() return 77 end } end
    H.units[name] = u
    if opts.player then H.players[name] = u end
    return u
end

function H.setAir(u, value) u._inAir = value end

function H.group(name, side, cat, units)
    local g = { _name = name, side = side, category = cat, _units = units }
    function g:getName() return self._name end
    function g:getUnits() return self._units end
    function g:isExist() return true end
    function g:getCoalition() return self.side end
    function g:getID() return 5 end
    function g:getController()
        return { setTask = function(_, task) table.insert(H.tasks, { group = name, task = task }) end }
    end
    H.groups[name] = g
    return g
end

function H.event(e) H.eventHandler:onEvent(e) end

function H.advance(t)
    while true do
        local idx, best
        for i, s in ipairs(H.scheduled) do
            if s.t <= t and (not best or s.t < best.t) then idx, best = i, s end
        end
        if not best then break end
        table.remove(H.scheduled, idx)
        H.now = math.max(H.now, best.t)
        local nextT = best.fn(best.arg, best.t)
        if nextT then table.insert(H.scheduled, { fn = best.fn, arg = best.arg, t = nextT }) end
    end
    H.now = t
end

return H
"""

SETUP = """
dcsLiberation = { plugins = { liberationapi = { theatre = true, gci = true,
                                                 jtac = true, record = true, debug = false } },
  ControlPoints = {
    { id = "a1", name = "Senaki", side = "blue", kind = "airfield", positionX = "1000", positionY = "2000",
      objectsTotal = "4", objectsAlive = "3", helipads = "0", playerBuilt = "false" },
    { id = "b2", name = "FARP 1", side = "blue", kind = "fob", positionX = "1500", positionY = "2500",
      objectsTotal = "0", objectsAlive = "0", helipads = "8", playerBuilt = "true" },
    { id = "c3", name = "Gudauta", side = "red", kind = "airfield", positionX = "5000", positionY = "6000",
      objectsTotal = "6", objectsAlive = "6", helipads = "0", playerBuilt = "false" },
  },
  FrontLines = { { blue = "a1", red = "c3", points = { "2000,3000", "3000,4000" } } },
}
"""


class Sim:
    def __init__(self) -> None:
        self.lua = lupa.lua51.LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(JSON_LIB.read_text(encoding="utf-8"))
        self.h = self.lua.execute(HARNESS)
        self.lua.execute(SETUP)
        self.lua.execute(PLUGIN.read_text(encoding="utf-8"))

    def run(self, seconds: float) -> None:
        self.h.advance(self.h.now + seconds)

    def unit(self, name: str, **opts):
        return self.h.unit(name, self.lua.table_from(self._convert(opts)))

    def _convert(self, value):
        if isinstance(value, dict):
            return {k: self._convert(v) for k, v in value.items()}
        return value

    def table(self, value):
        if isinstance(value, dict):
            return self.lua.table_from({k: self.table(v) for k, v in value.items()})
        if isinstance(value, list):
            return self.lua.table_from([self.table(v) for v in value])
        return value

    def event(self, **fields) -> None:
        self.h.event(self.lua.table_from(fields))

    def receive(self, **message) -> None:
        self.h.toReceive[len(self.h.toReceive) + 1] = json.dumps(message)

    def sent(self) -> list[dict]:
        return [json.loads(line) for line in self.h.sent.values()]

    def events(self, kind: str) -> list[dict]:
        return [
            m for m in self.sent() if m.get("type") == "lib_event" and m["event"] == kind
        ]


@pytest.fixture
def sim() -> Sim:
    return Sim()


def test_connects_and_announces_itself(sim: Sim) -> None:
    sim.run(3)
    messages = sim.sent()
    hello = next(m for m in messages if m["type"] == "mission_hello")
    assert hello["engine"] == "liberation"
    state = next(m for m in messages if m["type"] == "liberation_state")
    assert state["theatre"] == "Caucasus"
    by_name = {z["name"]: z for z in state["zones"]}
    assert by_name["Senaki"]["side"] == "blue"
    assert by_name["Senaki"]["units_alive"] == 3
    assert by_name["Senaki"]["units_total"] == 4
    assert by_name["FARP 1"]["player_built"] is True
    assert by_name["Gudauta"]["side"] == "red"
    assert state["links"] == [["a1", "c3"]]
    assert state["front_lines"][0]["points"][0]["x"] == 2000
    assert state["bullseye"] == {"x": 100, "z": 200}


def test_pings_and_reports_the_air_picture(sim: Sim) -> None:
    sim.unit("p1", inAir=True, player="Viper")
    sim.run(6)
    messages = sim.sent()
    assert any(m["type"] == "mission_ping" for m in messages)
    picture = next(m for m in messages if m["type"] == "air_picture")
    assert picture["bullseye"] == {"x": 100, "z": 200}


def test_ground_picture_lists_groups_per_side(sim: Sim) -> None:
    tank = sim.unit("t1", type="T-72B", side=1)
    friendly = sim.unit("m1", type="M-1 Abrams", side=2)
    sim.h.group("RedTanks", 1, 2, sim.lua.table_from([tank]))
    sim.h.group("BlueTanks", 2, 2, sim.lua.table_from([friendly]))
    sim.run(6)
    picture = next(m for m in sim.sent() if m["type"] == "air_picture")
    ground = {g["name"]: g for g in picture["ground"]}
    assert ground["RedTanks"]["side"] == 1
    assert ground["BlueTanks"]["side"] == 2
    assert ground["RedTanks"]["count"] == 1
    assert ground["RedTanks"]["type"] == "T-72B"


def test_a_sortie_is_recorded_end_to_end(sim: Sim) -> None:
    sim.run(2)
    jet = sim.unit("jet1", player="Viper", type="F-16C_50")
    tank = sim.unit("t1", type="T-72B", side=1, attr=sim.lua.table_from({"Tanks": True}))
    mig = sim.unit("m1", type="MiG-29S", side=1, attr=sim.lua.table_from({"Planes": True}))
    agm = sim.lua.eval('{ id_ = 1001, getTypeName = function() return "AGM-65D" end }')
    aim = sim.lua.eval('{ id_ = 1002, getTypeName = function() return "AIM-120C" end }')

    sim.event(id=3, initiator=jet)  # takeoff
    sim.h.setAir(jet, True)
    sim.run(30)
    sim.event(id=1, initiator=jet, weapon=agm)  # shot
    sim.event(id=2, initiator=jet, weapon=agm, target=tank)  # hit
    sim.event(id=2, initiator=jet, weapon=agm, target=tank)  # same weapon again
    sim.event(id=1, initiator=jet, weapon=aim)
    sim.event(id=28, initiator=jet, target=tank)  # kill
    sim.event(id=28, initiator=jet, target=mig)
    sim.run(600)
    sim.h.setAir(jet, False)
    sim.event(id=4, initiator=jet)  # land
    sim.run(30)

    assert len(sim.events("sortie_start")) == 1
    assert len(sim.events("shot")) == 2
    assert len(sim.events("hit")) == 1  # one hit per weapon
    kills = sim.events("kill")
    assert [k["category"] for k in kills] == ["tank", "aircraft"]
    assert [k["ground"] for k in kills] == [True, False]
    end = sim.events("sortie_end")[0]
    assert end["outcome"] == "landed"
    assert end["kills"] == 2
    assert end["ground_kills"] == 1
    assert end["shots"] == 2
    assert end["hits"] == 1
    assert end["airframe"] == "F-16C_50"
    assert end["name"] == "Viper"
    assert 600 <= end["duration"] <= 700


def test_death_and_ejection_outcomes(sim: Sim) -> None:
    sim.run(2)
    killed = sim.unit("j1", inAir=True, player="A")
    ejector = sim.unit("j2", inAir=True, player="B")
    sim.event(id=3, initiator=killed)
    sim.event(id=3, initiator=ejector)
    sim.event(id=5, initiator=killed)  # crash
    sim.event(id=6, initiator=ejector)  # ejection
    sim.event(id=5, initiator=ejector)  # the jet is lost
    sim.run(1)  # the bridge flushes its outbox on its next tick
    ends = {e["name"]: e for e in sim.events("sortie_end")}
    assert ends["A"]["outcome"] == "died"
    assert ends["B"]["outcome"] == "ejected"
    assert len(sim.events("eject")) == 1


def test_a_touch_and_go_does_not_end_the_sortie(sim: Sim) -> None:
    sim.run(2)
    jet = sim.unit("j1", inAir=True, player="A")
    sim.event(id=3, initiator=jet)
    sim.event(id=4, initiator=jet)  # touchdown
    sim.run(5)
    sim.event(id=3, initiator=jet)  # off again
    sim.run(40)
    assert sim.events("sortie_end") == []


def test_identity_comes_from_the_backend(sim: Sim) -> None:
    sim.run(2)
    sim.receive(type="identify", ucid="U1", name="Viper")
    sim.run(1)
    jet = sim.unit("j1", inAir=True, player="Viper")
    sim.event(id=3, initiator=jet)
    sim.run(1)
    assert sim.events("sortie_start")[0]["ucid"] == "U1"


def test_gci_and_jtac_orders_from_the_web(sim: Sim) -> None:
    sim.run(2)
    sim.unit("j1", inAir=True, player="Viper")
    friend = sim.unit("m1", type="M-1 Abrams", side=2)
    sim.h.group("BlueTanks", 2, 2, sim.lua.table_from([friend]))
    sim.receive(type="gci_screen", player="Viper", text="BRAA 270 20", call_id="c1")
    sim.receive(type="gci_screen", player="Viper", text="BRAA 270 20", call_id="c1")
    sim.receive(
        type="jtac_mark", mark="smoke", smoke="green", x=1234, z=5678, player="Viper"
    )
    sim.receive(type="jtac_move", group="BlueTanks", x=4000, z=4000)
    sim.receive(type="jtac_move", group="NoSuchGroup", x=4000, z=4000)
    sim.run(3)

    texts = [t.text for t in sim.h.texts.values()]
    assert texts.count("BRAA 270 20") == 1  # the duplicate call is not said twice
    smoke = sim.h.smoked[1]
    assert smoke.p.x == 1234 and smoke.p.z == 5678
    assert smoke.c == 0  # green
    assert len(sim.h.tasks) == 1
    assert sim.h.tasks[1].group == "BlueTanks"

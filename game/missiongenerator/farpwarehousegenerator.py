"""Dynamic spawn for FARP helicopter slots.

Static client slots on a FARP are brittle: every flight needs its own pad, the pads
must not overlap, and a slot is lost to the AI flight that took its place. Instead the
helicopters the air wing has left over are offered as DCS dynamic spawns on the FARP
pads, the same way airfields offer them.

DCS keeps that in the warehouse of each pad (every "Invisible FARP" unit is an
airbase of its own):

    dynamicSpawn      players may spawn from the warehouse stock
    allowHotStart     ...and start hot
    unlimitedAircrafts = false, with aircrafts.helicopters.<type>.initialAmount
                      so only the airframes the squadrons really own can be spawned

The squadron stock is split over the pads that are still free at mission start, so the
total on offer at a FARP is what the squadrons based there own (client slots draw from it too).
"""

from __future__ import annotations

import logging
from collections import defaultdict
from typing import TYPE_CHECKING

from dcs import Mission
from dcs.unitgroup import StaticGroup

if TYPE_CHECKING:
    from game import Game
    from game.theater import ControlPoint

#: DCS warehouse "wsType" ids of the helicopters. DCS ignores a stock entry that lacks
#: one, so a FARP with airframes on offer would list nothing while an empty one still
#: shows up with zero. Taken from the warehouse DCS itself writes.
WS_TYPES: dict[str, tuple[int, int, int, int]] = {
    "AH-64D": (1, 2, 6, 158), "AH-64A": (1, 2, 6, 157),
    "AH-64D_BLK_II": (1, 2, 6, 300), "SA342Mistral": (1, 2, 6, 291),
    "SA342M": (1, 2, 6, 289), "SA342L": (1, 2, 6, 290),
    "SA342Minigun": (1, 2, 6, 292), "SH-3W": (1, 2, 25, 164),
    "Mi-24P": (1, 2, 6, 296), "Mi-24V": (1, 2, 6, 152),
    "UH-60L_DAP": (1, 2, 6, 353), "UH-60L": (1, 2, 5, 354),
    "UH-60A": (1, 2, 25, 162), "CHAP_TigerUHT": (1, 2, 6, 344),
    "CH-53E": (1, 2, 25, 160), "Mi-8MT": (1, 2, 6, 151),
    "OH58D": (1, 2, 6, 333), "OH-58D": (1, 2, 6, 168),
    "Ka-50": (1, 2, 6, 155), "Ka-50_3": (1, 2, 6, 326),
    "CH-47Fbl1": (1, 2, 5, 329), "CH-47D": (1, 2, 25, 159),
    "AH-1W": (1, 2, 6, 163), "Ka-27": (1, 2, 25, 154),
    "Mi-26": (1, 2, 25, 153), "SH-60B": (1, 2, 6, 161),
    "Mi-28N": (1, 2, 6, 167), "UH-1H": (1, 2, 6, 166),
}


def stock_entry(unit_type: str, amount: int) -> dict:
    entry: dict = {"initialAmount": amount, "unlimited": False}
    if unit_type in WS_TYPES:
        entry["wsType"] = dict(enumerate(WS_TYPES[unit_type], start=1))
    return entry


#: Attribute the flight spawner uses to remember which pads of a FARP it has put an
#: aircraft on.
OCCUPIED_PADS_ATTRIBUTE = "_occupied_pad_ids"


def mark_pad_occupied(helipads: StaticGroup, pad_id: int) -> None:
    occupied: set[int] = getattr(helipads, OCCUPIED_PADS_ATTRIBUTE, set())
    occupied.add(pad_id)
    setattr(helipads, OCCUPIED_PADS_ATTRIBUTE, occupied)


class FarpWarehouseGenerator:
    def __init__(
        self,
        mission: Mission,
        game: Game,
        helipads: dict[ControlPoint, StaticGroup],
    ) -> None:
        self.mission = mission
        self.game = game
        self.helipads = helipads

    def generate(self) -> None:
        if not self.game.settings.farp_dynamic_spawn:
            return
        for cp, group in self.helipads.items():
            self.generate_for_farp(cp, group)

    @staticmethod
    def stock_for(cp: ControlPoint) -> dict[str, int]:
        """Every helicopter the air wing at this FARP owns.

        The client slots of the FARP's flights draw from the same warehouse as the
        dynamic spawns: with only the unfragged airframes in it, the slots went grey
        once the leftovers had been used (40 minutes into a mission).
        """
        stock: dict[str, int] = defaultdict(int)
        for squadron in cp.squadrons:
            if not squadron.aircraft.helicopter:
                continue
            if squadron.owned_aircraft > 0:
                stock[squadron.aircraft.dcs_unit_type.id] += squadron.owned_aircraft
        return dict(stock)

    def generate_for_farp(self, cp: ControlPoint, group: StaticGroup) -> None:
        stock = self.stock_for(cp)

        # DCS treats a FARP group as one airbase and reads its dynamic spawn settings
        # from the FIRST unit of the group, so the whole stock sits there. The order of
        # the units must not change: the flights are linked to that first unit.
        lead = group.units[0]
        warehouse = self.mission.warehouses.warehouses.setdefault(
            int(lead.id), self._new_warehouse(cp)
        )
        warehouse["dynamicSpawn"] = True
        warehouse["allowHotStart"] = True
        # Unlimited, like the airfields. A limited warehouse is drawn on by the
        # client slots of the FARP's flights as well, so they went grey once the stock
        # was used up. Players must be able to re-slot after losing a helicopter.
        warehouse["unlimitedAircrafts"] = True

        logging.info(
            "FARP %s: dynamic spawn, stock %s on pad %s",
            cp.name,
            stock or "none",
            lead.name,
        )

    def _new_warehouse(self, cp: ControlPoint) -> dict:
        # Imported here so the module can be loaded without the terrain package
        # being initialised by the caller.
        from dcs.terrain.terrain import Warehouse

        warehouse = Warehouse().dict()
        warehouse["coalition"] = "BLUE" if cp.captured else "RED"
        return warehouse

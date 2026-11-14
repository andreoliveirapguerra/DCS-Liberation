from types import SimpleNamespace

from dcs import Mission
from dcs.terrain import Caucasus
from dcs.unit import InvisibleFARP
from dcs.helicopters import AH_64D_BLK_II, CH_47Fbl1
from dcs.planes import F_16C_50

from game.missiongenerator.farpwarehousegenerator import (
    FarpWarehouseGenerator,
    mark_pad_occupied,
)
from game.settings import Settings


class FakeFarp(SimpleNamespace):
    __hash__ = object.__hash__


def aircraft(unit_type, helicopter):
    return SimpleNamespace(dcs_unit_type=unit_type, helicopter=helicopter)


def squadron(unit_type, helicopter, untasked):
    return SimpleNamespace(
        aircraft=aircraft(unit_type, helicopter),
        owned_aircraft=untasked,
        untasked_aircraft=0,
    )


def make_farp(mission: Mission, pads: int):
    country = mission.country("USA")
    point = Caucasus().airports["Batumi"].position
    group = mission.farp(country, "FARP 1_helipad_0", point, farp_type="InvisibleFARP")
    for i in range(1, pads):
        group.add_unit(InvisibleFARP(mission.terrain, mission.next_unit_id(), f"p{i}"))
    return group


def stock_of(mission: Mission, group) -> dict[str, int]:
    total: dict[str, int] = {}
    for pad in group.units:
        warehouse = mission.warehouses.warehouses.get(int(pad.id))
        if warehouse is None:
            continue
        for name, row in warehouse["aircrafts"].get("helicopters", {}).items():
            total[name] = total.get(name, 0) + row["initialAmount"]
    return total


def generator(mission, squadrons, group, enabled=True):
    settings = Settings()
    settings.farp_dynamic_spawn = enabled
    cp = FakeFarp(name="FARP 1", captured=True, squadrons=squadrons)
    game = SimpleNamespace(settings=settings)
    return FarpWarehouseGenerator(mission, game, {cp: group})


def test_first_pad_is_an_unlimited_dynamic_spawn_airbase() -> None:
    mission = Mission(Caucasus())
    group = make_farp(mission, 4)
    order = [pad.id for pad in group.units]
    mark_pad_occupied(group, int(group.units[0].id))
    squadrons = [squadron(AH_64D_BLK_II, True, 12), squadron(CH_47Fbl1, True, 3)]
    generator(mission, squadrons, group).generate()

    assert [pad.id for pad in group.units] == order
    warehouse = mission.warehouses.warehouses[int(group.units[0].id)]
    assert warehouse["dynamicSpawn"] is True
    assert warehouse["allowHotStart"] is True
    assert warehouse["unlimitedAircrafts"] is True
    assert warehouse["coalition"] == "BLUE"


def test_disabled_leaves_warehouses_alone() -> None:
    mission = Mission(Caucasus())
    group = make_farp(mission, 2)
    generator(
        mission, [squadron(AH_64D_BLK_II, True, 4)], group, enabled=False
    ).generate()
    assert not any(
        w.get("dynamicSpawn") for w in mission.warehouses.warehouses.values()
    )


def test_survives_a_save_round_trip(tmp_path) -> None:
    mission = Mission(Caucasus())
    group = make_farp(mission, 3)
    generator(mission, [squadron(AH_64D_BLK_II, True, 5)], group).generate()
    path = tmp_path / "farp.miz"
    mission.save(path)

    loaded = Mission(Caucasus())
    loaded.load_file(str(path))
    assert loaded.warehouses.warehouses[int(group.units[0].id)]["dynamicSpawn"]

from typing import Any, Dict, Type

from dcs.planes import PlaneType, Su_30
from dcs.weapons_data import Weapons

from game.modsupport import planemod
from pydcs_extensions.weapon_injector import inject_weapons


def _weapon(clsid: str, name: str, weight: int) -> Dict[str, Any]:
    return {"clsid": clsid, "name": name, "weight": weight}


class FlankerWeapons:
    """Missiles from the Su-30 (Codename Flanker) weapon pack.

    The Su-30SM and Su-35S mods both draw their stores from this pack. The pack is
    compiled so the names and weights are best effort; the CLSIDs are what matter.
    """

    # Air-to-air
    SU30_R27R = _weapon("{SU30_R27R}", "R-27R (AA-10 Alamo-A, Semi-Act Rdr)", 253)
    SU30_R27T = _weapon("{SU30_R27T}", "R-27T (AA-10 Alamo-B, IR)", 254)
    SU30_R27ER = _weapon("{SU30_R27ER}", "R-27ER (AA-10 Alamo-C, Semi-Act ER)", 350)
    SU30_R27ET = _weapon("{SU30_R27ET}", "R-27ET (AA-10 Alamo-D, IR ER)", 343)
    SU30_R27EP = _weapon("{SU30_R27EP}", "R-27EP (AA-10 Alamo, Passive ER)", 350)
    SU30_R27EA = _weapon("{SU30_R27EA}", "R-27EA (AA-10 Alamo, Active ER)", 350)
    SU30_R27P = _weapon("{SU30_R27P}", "R-27P (AA-10 Alamo, Passive)", 253)
    SU30_R77 = _weapon("{SU30_R77}", "R-77 (AA-12 Adder, Active Rdr)", 175)
    SU30_R771 = _weapon("{SU30_R771}", "R-77-1 (AA-12 Adder, Active Rdr)", 175)
    SU30_R77M = _weapon("{SU30_R77M}", "R-77M (Active Rdr)", 190)
    SU30_R77PD = _weapon("{SU30_R77PD}", "R-77PD (Active Rdr, Ramjet)", 190)
    SU30_RVVAE = _weapon("{SU30_RVVAE}", "RVV-AE (Active Rdr)", 175)
    SU30_RVVSD = _weapon("{SU30_RVVSD}", "RVV-SD (Active Rdr)", 190)
    SU30_R37M_AA = _weapon("{SU30-R37M-AA}", "R-37M (AA-13 Axehead, Active Rdr)", 600)
    Su30_R_73L_AA = _weapon("{Su30-R-73L-AA}", "R-73L (AA-11 Archer, IR)", 105)
    Su30_R_73M_AA = _weapon("{Su30-R-73M-AA}", "R-73M (AA-11 Archer, IR)", 105)
    Su30_R_74M2_AA = _weapon("{Su30-R-74M2-AA}", "R-74M2 (IR)", 106)
    Su30_RVV_MD2_AA = _weapon("{Su30-RVV-MD2-AA}", "RVV-MD2 (IR)", 106)
    Su30_DERBY_ER = _weapon("{Su30_DERBY_ER}", "Derby-ER (Active Rdr)", 118)
    Su30_ASTRA = _weapon("{Su30_ASTRA}", "Astra (Active Rdr)", 154)

    # Air-to-ground / anti-ship
    SU30_KH29L = _weapon("{SU30_KH29L}", "Kh-29L (AS-14 Kedge, Laser)", 657)
    SU30_KH29TE = _weapon("{SU30_KH29TE}", "Kh-29TE (AS-14 Kedge, TV)", 690)
    SU30_KH_31A = _weapon("{SU30_KH_31A}", "Kh-31A (AS-17 Krypton, AShM)", 610)
    SU30_KH31AD = _weapon("{SU30_KH31AD}", "Kh-31AD (AS-17 Krypton, AShM ER)", 610)
    SU30_KH31P = _weapon("{SU30_KH31P}", "Kh-31P (AS-17 Krypton, ARM)", 600)
    SU30_KH31PD = _weapon("{SU30_KH31PD}", "Kh-31PD (AS-17 Krypton, ARM ER)", 600)
    SU30_KH36 = _weapon("{SU30_KH36}", "Kh-36", 600)
    SU30_KH38MAE = _weapon("{SU30_KH38MAE}", "Kh-38MAE (Active Rdr)", 520)
    SU30_KH38MLE = _weapon("{SU30_KH38MLE}", "Kh-38MLE (Laser)", 520)
    SU30_KH38MTE = _weapon("{SU30_KH38MTE}", "Kh-38MTE (IR)", 520)
    SU30_KH59M = _weapon("{SU30_KH59M}", "Kh-59M (AS-18 Kazoo)", 930)
    SU30_KH59MK = _weapon("{SU30_KH59MK}", "Kh-59MK (AS-18 Kazoo, AShM)", 930)
    SU30_KH59MK2 = _weapon("{SU30_KH59MK2}", "Kh-59MK2", 960)
    Su30_KH_35A = _weapon("{Su30_KH_35A}", "Kh-35A (AS-20 Kayak, AShM)", 520)
    Su30_KH_35UE = _weapon("{Su30_KH_35UE}", "Kh-35UE (AS-20 Kayak, AShM)", 520)
    SU30_RudraM1 = _weapon("{SU30_RudraM1}", "Rudra-M1 (ARM)", 140)
    BRAHMOS_S = _weapon("{BRAHMOS_S}", "BrahMos (AShM)", 2900)
    BRAHMOS_AG = _weapon("{BRAHMOS_AG}", "BrahMos (Land attack)", 2900)
    BRAHMOS_SEAD = _weapon("{BRAHMOS_SEAD}", "BrahMos (SEAD)", 2900)

    # Pods
    SU30_APK_9 = _weapon("{SU30_APK-9}", "APK-9 data link pod", 150)
    SU30_LITENING_POD = _weapon("{SU30_LITENING_POD}", "LITENING targeting pod", 208)
    SU30_DAMOCLES = _weapon("{SU30_DAMOCLES}", "DAMOCLES targeting pod", 265)
    SU30_SAP_518_L = _weapon("{SU30_SAP_518_L}", "SAP-518 ECM pod (left)", 150)
    SU30_SAP_518_R = _weapon("{SU30_SAP_518_R}", "SAP-518 ECM pod (right)", 150)


inject_weapons(FlankerWeapons)

_AIR_TO_AIR = [
    "SU30_R27R", "SU30_R27T", "SU30_R27ER", "SU30_R27ET", "SU30_R27EP",
    "SU30_R27EA", "SU30_R27P", "SU30_R77", "SU30_R771", "SU30_R77M", "SU30_R77PD",
    "SU30_RVVAE", "SU30_RVVSD", "SU30_R37M_AA", "Su30_R_73L_AA", "Su30_R_73M_AA",
    "Su30_R_74M2_AA", "Su30_RVV_MD2_AA", "Su30_DERBY_ER", "Su30_ASTRA",
]  # fmt: skip
_AIR_TO_GROUND = [
    "SU30_KH29L", "SU30_KH29TE", "SU30_KH_31A", "SU30_KH31AD", "SU30_KH31P",
    "SU30_KH31PD", "SU30_KH36", "SU30_KH38MAE", "SU30_KH38MLE", "SU30_KH38MTE",
    "SU30_KH59M", "SU30_KH59MK", "SU30_KH59MK2", "Su30_KH_35A", "Su30_KH_35UE",
    "SU30_RudraM1", "BRAHMOS_S", "BRAHMOS_AG", "BRAHMOS_SEAD",
]  # fmt: skip

# Which stock Su-30 station each of the 12 mod stations is modelled on. The stock
# pydcs Su-30 only has 10 stations; the mods hang stores on 12.
_STATION_MODEL = {
    1: 1, 2: 2, 3: 3, 4: 4, 5: 7, 6: 5, 7: 5, 8: 7, 9: 4, 10: 3, 11: 2, 12: 10,
}  # fmt: skip
# Which stations the pods can go on: ECM pods on the wing tips (left = 1, right = 12),
# the APK-9 pod on the inboard-wing stations, targeting pods under the fuselage/wing.
_POD_STATIONS = {
    "SU30_SAP_518_L": {1},
    "SU30_SAP_518_R": {12},
    "L_081_Fantasmagoria_ELINT_pod": {12},
    "SU30_APK_9": {4, 5, 6, 7, 8, 9},
    "SU30_LITENING_POD": {5, 6, 7, 8},
    "SU30_DAMOCLES": {5, 6, 7, 8},
}
# Wing tips only carry air-to-air missiles and pods.
_AIR_TO_AIR_ONLY = {1, 12}


def _station(number: int) -> Type[Any]:
    source = getattr(Su_30, f"Pylon{_STATION_MODEL[number]}")
    attrs: Dict[str, Any] = {}
    for name, value in vars(source).items():
        if isinstance(value, tuple):
            attrs[name] = (number, value[1])
    wanted = list(_AIR_TO_AIR)
    if number not in _AIR_TO_AIR_ONLY:
        wanted += _AIR_TO_GROUND
    wanted += [n for n, stations in _POD_STATIONS.items() if number in stations]
    for name in wanted:
        attrs.setdefault(name, (number, getattr(Weapons, name)))
    return type(f"Pylon{number}", (), attrs)


def _flanker_pylons() -> Dict[str, Any]:
    members: Dict[str, Any] = {f"Pylon{n}": _station(n) for n in range(1, 13)}
    members["pylons"] = set(range(1, 13))
    return members


@planemod
class Su_30SM(PlaneType):
    """Su-30SM from the Su-30 (Codename Flanker) mod."""

    id = "Su-30SM"
    flyable = True
    height = Su_30.height
    width = Su_30.width
    length = Su_30.length
    fuel_max = Su_30.fuel_max
    max_speed = Su_30.max_speed
    chaff = Su_30.chaff
    flare = Su_30.flare
    charge_total = Su_30.charge_total
    chaff_charge_size = Su_30.chaff_charge_size
    flare_charge_size = Su_30.flare_charge_size
    category = Su_30.category
    livery_name = "SU-30SM"
    tasks = Su_30.tasks
    task_default = Su_30.task_default


@planemod
class Su_35S(PlaneType):
    """Su-35S from the Su-35 (Codename Flanker) mod."""

    id = "Su-35S"
    flyable = True
    height = 6.36
    width = 15.3
    length = 21.9
    fuel_max = 11500
    max_speed = 2500
    chaff = 96
    flare = 96
    charge_total = 192
    chaff_charge_size = 1
    flare_charge_size = 1
    category = Su_30.category
    livery_name = "SU-35S"
    tasks = Su_30.tasks
    task_default = Su_30.task_default


for _plane in (Su_30SM, Su_35S):
    for _name, _value in _flanker_pylons().items():
        setattr(_plane, _name, _value)

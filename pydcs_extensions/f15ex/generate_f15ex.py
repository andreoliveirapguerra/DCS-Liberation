"""Generates f15ex.py from an installed F-15EX mod.

    python -m pydcs_extensions.f15ex.generate_f15ex "<Saved Games>/Mods/aircraft/F-15EX V3"

The mod's aircraft files (F15EX.lua, F15EX_CFT.lua, F15IA.lua) list every
station and the exact stores it accepts, and its Weapons folder declares each
mod store with a display name and a weight. This reads both and writes a pydcs
plane class per variant: stock stores are referenced from pydcs, mod stores
are injected. Re-run it after a mod update.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

from dcs.weapons_data import Weapons, weapon_ids

VARIANTS = [
    # (lua file, python class name, unit id)
    ("F15EX_CFT.lua", "F_15EX_CFT", "F15EX_CFT"),
    ("F15EX.lua", "F_15EX", "F15EX"),
    ("F15IA.lua", "F_15IA", "F15IA"),
]

OUT = Path(__file__).with_name("f15ex.py")


def block_after(text: str, start: int, open_ch: str, close_ch: str) -> str:
    """The balanced block opening at the first open_ch at or after start."""
    i = text.index(open_ch, start)
    depth = 0
    for j in range(i, len(text)):
        if text[j] == open_ch:
            depth += 1
        elif text[j] == close_ch:
            depth -= 1
            if depth == 0:
                return text[i : j + 1]
    return text[i:]


def strip_comments(text: str) -> str:
    text = re.sub(r"--\[\[.*?\]\]", "", text, flags=re.S)
    return re.sub(r"--[^\n]*", "", text)


def mod_weapons(mod: Path) -> dict[str, tuple[str, float]]:
    """CLSID -> (display name, weight) for every store the mod declares."""
    out: dict[str, tuple[str, float]] = {}
    for path in mod.rglob("*.lua"):
        text = strip_comments(path.read_text(encoding="utf-8", errors="ignore"))
        for match in re.finditer(r"declare_loadout\s*\(", text):
            block = block_after(text, match.start(), "(", ")")
            clsid = re.search(r"CLSID\s*=\s*[\"']([^\"']+)[\"']", block)
            if not clsid:
                continue
            name = re.search(r"displayName\s*=\s*_?\(?\s*[\"']([^\"']+)[\"']", block)
            weight = re.search(r"\bWeight\s*=\s*([\d.]+)", block)
            out.setdefault(
                clsid.group(1),
                (
                    name.group(1) if name else clsid.group(1).strip("{}"),
                    float(weight.group(1)) if weight else 0.0,
                ),
            )
    return out


#: Station tags the mod builds per-station stores for at load time
#: (Weapons/Loadouts/EX_Stations.lua), which have no declaration to read.
STATION_LABELS = {
    "STA2A": "station 2A", "STA2B": "station 2B", "STA11A": "station 11A",
    "STA11B": "station 11B", "FUS_LF": "fuselage LF", "FUS_LA": "fuselage LA",
    "FUS_RF": "fuselage RF", "FUS_RA": "fuselage RA", "CFT_F": "CFT front",
    "CFT_A": "CFT aft", "CFT_RA": "CFT rear aft",
}
#: Approximate missile weights (kg) for those generated stores.
BASE_WEIGHTS = {
    "AIM-120": 161, "AIM-260A": 178, "AIM-9X": 85, "AIM-200A": 150,
    "AIM-174B": 850, "PYTHON-5": 105, "Python-5": 105,
}


def generated_store(clsid: str) -> tuple[str, float] | None:
    """Name and weight for a per-station store the mod generates at load."""
    body = clsid.strip("{}")
    if body.startswith("F15EX_"):
        body = body[len("F15EX_"):]
    for tag, label in STATION_LABELS.items():
        if body.endswith("_" + tag):
            weapon = body[: -len(tag) - 1]
            weight = next((w for key, w in BASE_WEIGHTS.items() if weapon.startswith(key)), 0)
            return f"{weapon} ({label})", float(weight)
    return None


def number(text: str, key: str, default: float) -> float:
    match = re.search(rf"\b{key}\s*=\s*([\d.]+)", text)
    return float(match.group(1)) if match else default


def stations(text: str) -> dict[int, list[str]]:
    out: dict[int, list[str]] = {}
    for match in re.finditer(r"\bpylon\s*\(\s*(\d+)\s*,", text):
        number_ = int(match.group(1))
        call = block_after(text, match.start(), "(", ")")
        clsids = [
            c
            for c in re.findall(r"CLSID\s*=\s*[\"']([^\"']+)[\"']", call)
            if c != "<CLEAN>"
        ]
        out.setdefault(number_, [])
        for clsid in clsids:
            if clsid not in out[number_]:
                out[number_].append(clsid)
    return out


def identifier(text: str) -> str:
    ident = re.sub(r"\W+", "_", text).strip("_")
    if not ident or ident[0].isdigit():
        ident = "W_" + ident
    return ident


def main(mod: Path) -> None:
    declared = mod_weapons(mod)
    # A previous run's f15ex.py may already have injected the mod stores into
    # pydcs's weapon tables (importing this package loads it); those are still
    # mod stores, not stock ones.
    already: set[str] = set()
    try:
        from pydcs_extensions.f15ex.f15ex import F15EXWeapons as previous

        already = {v["clsid"] for v in vars(previous).values() if isinstance(v, dict)}
    except Exception:
        pass
    stock = {clsid: attr for attr, value in vars(Weapons).items()
             if isinstance(value, dict) and "clsid" in value
             for clsid in [value["clsid"]] if clsid not in already}
    injected: dict[str, str] = {}  # clsid -> attribute name

    variants = []
    for lua, cls, unit_id in VARIANTS:
        path = mod / lua
        if not path.exists():
            continue
        text = strip_comments(path.read_text(encoding="utf-8", errors="ignore"))
        variants.append((cls, unit_id, text, stations(text)))
        for clsids in variants[-1][3].values():
            for clsid in clsids:
                if (clsid in weapon_ids and clsid not in already) or clsid in injected:
                    continue
                attr = identifier(clsid)
                while attr in injected.values() or hasattr(Weapons, attr):
                    attr += "_"
                injected[clsid] = attr

    lines = [
        '"""F-15EX mod (Spino) aircraft for pydcs.',
        "",
        "GENERATED by generate_f15ex.py from the installed mod; do not edit by hand.",
        '"""',
        "",
        "from dcs import task",
        "from dcs.planes import PlaneType",
        "from dcs.weapons_data import Weapons",
        "",
        "from game.modsupport import planemod",
        "from pydcs_extensions.weapon_injector import inject_weapons",
        "",
        "",
        "class F15EXWeapons:",
    ]
    for clsid, attr in sorted(injected.items(), key=lambda kv: kv[1]):
        name, weight = declared.get(clsid) or generated_store(clsid) or (clsid.strip("{}"), 0.0)
        lines.append(
            f"    {attr} = {{\"clsid\": {clsid!r}, \"name\": {name!r}, \"weight\": {weight:g}}}"
        )
    if not injected:
        lines.append("    pass")
    lines += ["", "", "inject_weapons(F15EXWeapons)", ""]

    def ref(clsid: str) -> tuple[str, str]:
        if clsid in injected:
            return injected[clsid], f"F15EXWeapons.{injected[clsid]}"
        attr = stock.get(clsid)
        if attr is None:
            attr = identifier(clsid)
        return attr, f"Weapons.{attr}"

    for cls, unit_id, text, pylons in variants:
        fuel = number(text, "M_fuel_max", 6146)
        lines += [
            "",
            "@planemod",
            f"class {cls}(PlaneType):",
            f"    id = {unit_id!r}",
            "    flyable = True",
            f"    height = {number(text, 'height', 5.63):g}",
            f"    width = {number(text, 'wing_span', 13.05):g}",
            f"    length = {number(text, 'length', 19.43):g}",
            f"    fuel_max = {fuel:g}",
            f"    max_speed = {number(text, 'V_max_h', 740) * 3.6:g}",
            "    chaff = 120",
            "    flare = 120",
            "    charge_total = 360",
            "    chaff_charge_size = 1",
            "    flare_charge_size = 2",
            "    eplrs = True",
            '    category = "Interceptor"',
            "    radio_frequency = 251",
            f"    livery_name = {unit_id!r}",
            "",
        ]
        for number_ in sorted(pylons):
            lines.append(f"    class Pylon{number_}:")
            seen = set()
            body = []
            for clsid in pylons[number_]:
                attr, expr = ref(clsid)
                if attr in seen:
                    continue
                seen.add(attr)
                body.append(f"        {attr} = ({number_}, {expr})")
            lines += body or ["        pass"]
            lines.append("")
        lines += [
            f"    pylons = {set(sorted(pylons))!r}",
            "",
            "    tasks = [",
            "        task.CAP,",
            "        task.Escort,",
            "        task.FighterSweep,",
            "        task.Intercept,",
            "        task.Reconnaissance,",
            "        task.GroundAttack,",
            "        task.CAS,",
            "        task.SEAD,",
            "        task.RunwayAttack,",
            "        task.AntishipStrike,",
            "    ]",
            "    task_default = task.CAP",
            "",
        ]
    OUT.write_text("\n".join(lines).rstrip() + "\n", encoding="utf-8")
    print(f"wrote {OUT}: {len(variants)} variants, {len(injected)} injected stores")




# ---------------------------------------------------------------- payloads

PAYLOAD_DIR = Path(__file__).resolve().parents[2] / "resources" / "customized_payloads"

#: Liberation picks a payload by name per flight type ("Liberation <type>").
AIR_TO_AIR_TASKS = ["BARCAP", "TARCAP", "Intercept", "Escort", "Fighter sweep", "SEAD Escort"]
PREFERRED_CAP = [
    "AIM-120D-3*10, AIM-9X*2, Fuel*2, IRST",
    "AIM-120D-3*10, Python-5*2, Fuel*2, IRST",
]
APKWS = "{APKWS_II_IRx21}"
TARGETING_POD = "{AN_AAQ_33}"


def _read_payloads(path: Path) -> dict:
    from dcs.lua.parse import loads

    text = path.read_text(encoding="utf-8", errors="ignore")
    body = text.split("local unitPayloads =", 1)[1].rsplit("return unitPayloads", 1)[0]
    return loads("unitPayloads = " + body)["unitPayloads"]


def _payload_list(data: dict) -> list[dict]:
    payloads = data.get("payloads") or {}
    return [payloads[k] for k in sorted(payloads)] if isinstance(payloads, dict) else list(payloads)


def write_payloads(mod: Path) -> None:
    """Mod default loadouts, plus the "Liberation <task>" ones the planner uses."""
    from dcs.lua.serialize import dumps


    import importlib

    module = importlib.import_module("pydcs_extensions.f15ex.f15ex")
    for _, cls_name, unit_id in VARIANTS:
        source = mod / "UnitPayloads" / f"{unit_id}.lua"
        plane = getattr(module, cls_name, None)
        if not source.exists() or plane is None:
            continue
        data = _read_payloads(source)
        payloads = _payload_list(data)
        by_name = {p.get("name"): p for p in payloads}
        base = next((by_name[n] for n in PREFERRED_CAP if n in by_name), payloads[0])

        def station_accepts(number: int, clsid: str) -> bool:
            pylon = getattr(plane, f"Pylon{number}", None)
            return pylon is not None and any(
                isinstance(v, tuple) and v[1]["clsid"] == clsid for v in vars(pylon).values()
            )

        def with_stations(changes: dict[int, str]) -> dict:
            pylons = {p["num"]: p["CLSID"] for p in _payload_list({"payloads": base["pylons"]})}
            pylons.update(changes)
            return {i + 1: {"CLSID": c, "num": n} for i, (n, c) in enumerate(sorted(pylons.items()))}

        extra = []
        for task in AIR_TO_AIR_TASKS:
            extra.append({"name": f"Liberation {task}", "pylons": with_stations({}),
                          "tasks": {1: 11}})
        cas = {n: APKWS for n in (2, 14) if station_accepts(n, APKWS)}
        tgp = next((n for n in sorted(plane.pylons) if station_accepts(n, TARGETING_POD)), None)
        if tgp:
            cas[tgp] = TARGETING_POD
        if cas:
            extra.append({"name": "Liberation CAS", "pylons": with_stations(cas),
                          "tasks": {1: 31}})
            extra.append({"name": "Liberation BAI", "pylons": with_stations(cas),
                          "tasks": {1: 31}})

        out_payloads = {i + 1: p for i, p in enumerate(extra + payloads)}
        result = {"name": unit_id, "payloads": out_payloads, "unitType": unit_id}
        text = "local unitPayloads = " + dumps(result, indent=1) + "\nreturn unitPayloads\n"
        (PAYLOAD_DIR / f"{unit_id}.lua").write_text(text.replace("\n", "\r\n"), encoding="utf-8")
        print(f"wrote payloads for {unit_id}: {len(extra)} Liberation + {len(payloads)} mod")


if __name__ == "__main__":
    main(Path(sys.argv[1]))
    write_payloads(Path(sys.argv[1]))

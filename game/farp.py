"""Purchasing of player-built FARPs."""

from __future__ import annotations

import math
from typing import TYPE_CHECKING

from dcs import Point

from game.point_with_heading import PointWithHeading
from game.theater.controlpoint import Fob
from game.utils import Heading, meters, nautical_miles

if TYPE_CHECKING:
    from game import Game

#: Price of a FARP, in millions (same unit as aircraft prices), is a base price plus
#: a price per helipad (and so helicopter parking spot).
FARP_BASE_COST = 10
FARP_COST_PER_HELIPAD = 3
DEFAULT_HELIPADS = 8
MAX_HELIPADS = 16
#: Distance between neighbouring helipads. Each pad gets its fuel/ammo statics 35m
#: ahead of it, so rows are spaced further apart than columns.
HELIPAD_ROW_SPACING = meters(70)
HELIPAD_COLUMN_SPACING = meters(45)
HELIPADS_PER_ROW = 4
#: Minimum distance to any other control point.
MIN_DISTANCE_TO_CONTROL_POINT = nautical_miles(1.5)
#: A FARP must be within this distance of an existing friendly control point.
MAX_DISTANCE_TO_FRIENDLY_CONTROL_POINT = nautical_miles(120)


class FarpPurchaseError(Exception):
    """Raised when a FARP cannot be bought at the requested location."""


def _next_farp_name(game: Game) -> str:
    existing = {cp.name for cp in game.theater.controlpoints}
    index = 1
    while f"FARP {index}" in existing:
        index += 1
    return f"FARP {index}"


def farp_cost(helipads: int) -> int:
    return FARP_BASE_COST + FARP_COST_PER_HELIPAD * helipads


def _helipads_around(center: Point, count: int) -> list[PointWithHeading]:
    """Lays the pads out in rows of four, facing north, centered on the point."""
    rows = math.ceil(count / HELIPADS_PER_ROW)
    pads = []
    for i in range(count):
        col = i % HELIPADS_PER_ROW
        row = i // HELIPADS_PER_ROW
        pads.append(
            PointWithHeading(
                center.x + (row - (rows - 1) / 2) * HELIPAD_ROW_SPACING.meters,
                center.y
                + (col - (HELIPADS_PER_ROW - 1) / 2) * HELIPAD_COLUMN_SPACING.meters,
                Heading.from_degrees(0),
                center._terrain,
            )
        )
    return pads


def validate_farp_location(game: Game, point: Point, player: bool = True) -> None:
    """Raises FarpPurchaseError if a FARP can't be built at the point."""
    theater = game.theater
    if not theater.is_on_land(point):
        raise FarpPurchaseError("A FARP can only be built on land.")

    nearest_friendly = math.inf
    for cp in theater.controlpoints:
        distance = point.distance_to_point(cp.position)
        if distance < MIN_DISTANCE_TO_CONTROL_POINT.meters:
            raise FarpPurchaseError(f"Too close to {cp.name}.")
        if cp.is_friendly(player):
            nearest_friendly = min(nearest_friendly, distance)

    if nearest_friendly > MAX_DISTANCE_TO_FRIENDLY_CONTROL_POINT.meters:
        raise FarpPurchaseError(
            "A FARP must be within "
            f"{MAX_DISTANCE_TO_FRIENDLY_CONTROL_POINT.nautical_miles:.0f}nm of a "
            "friendly base."
        )


def purchase_farp(
    game: Game, point: Point, helipads: int = DEFAULT_HELIPADS, player: bool = True
) -> Fob:
    """Buys a FARP at the given location and adds it to the theater."""
    if not 1 <= helipads <= MAX_HELIPADS:
        raise FarpPurchaseError(f"A FARP needs 1 to {MAX_HELIPADS} helipads.")
    cost = farp_cost(helipads)
    coalition = game.coalition_for(player)
    if coalition.budget < cost:
        raise FarpPurchaseError(
            f"Not enough money: a FARP costs {cost}M, only "
            f"{coalition.budget:.0f}M available."
        )
    validate_farp_location(game, point, player)

    fob = Fob(_next_farp_name(game), point, game.theater, starts_blue=player)
    fob.player_built = True
    fob.helipads = _helipads_around(point, helipads)
    game.theater.add_controlpoint(fob)

    fob.finish_init(game)
    fob.connected_objectives = []
    fob.initialize_turn_0(game.laser_code_registry)

    coalition.adjust_budget(-cost)

    # Cached per-target airfield lists don't know about the new control point.
    from game.ato.closestairfields import ObjectiveDistanceCache

    ObjectiveDistanceCache.closest_airfields = {}

    game.blue.update_transit_network()
    game.red.update_transit_network()
    return fob

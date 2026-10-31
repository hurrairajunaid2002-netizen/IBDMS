"""
Nearby blood-bank lookup via the OpenStreetMap Overpass API.

No API key required. Results are cached briefly per rounded location so repeated
polls do not hammer Overpass, and every failure degrades to an empty list rather
than breaking a blood request.
"""

from __future__ import annotations

import math
import time
from typing import List, Optional

import httpx

_OVERPASS_ENDPOINTS = [
    "https://overpass-api.de/api/interpreter",
    "https://overpass.kumi.systems/api/interpreter",
]

# Overpass rejects requests without a descriptive User-Agent (HTTP 406).
_HEADERS = {
    "User-Agent": "IBDMS/1.0 (blood donation management; FYP project)",
    "Accept": "application/json",
}

# rounded (lat, lon, radius) -> (timestamp, results)
_CACHE: dict[tuple, tuple[float, list]] = {}
_CACHE_TTL_SECONDS = 600  # 10 minutes
_EARTH_RADIUS_KM = 6371.0


def _haversine(lat1: float, lon1: float, lat2: float, lon2: float) -> float:
    dlat = math.radians(lat2 - lat1)
    dlon = math.radians(lon2 - lon1)
    a = (
        math.sin(dlat / 2) ** 2
        + math.cos(math.radians(lat1))
        * math.cos(math.radians(lat2))
        * math.sin(dlon / 2) ** 2
    )
    return _EARTH_RADIUS_KM * 2 * math.asin(min(1.0, math.sqrt(a)))


def _build_query(lat: float, lon: float, radius_m: int) -> str:
    # Blood banks are tagged a few different ways in OSM; cover the common ones.
    return (
        "[out:json][timeout:20];"
        "("
        f'node["amenity"="blood_bank"](around:{radius_m},{lat},{lon});'
        f'way["amenity"="blood_bank"](around:{radius_m},{lat},{lon});'
        f'node["healthcare"="blood_donation"](around:{radius_m},{lat},{lon});'
        f'way["healthcare"="blood_donation"](around:{radius_m},{lat},{lon});'
        f'node["healthcare"="blood_bank"](around:{radius_m},{lat},{lon});'
        f'way["healthcare"="blood_bank"](around:{radius_m},{lat},{lon});'
        ");"
        "out center tags;"
    )


def _address(tags: dict) -> Optional[str]:
    parts = [
        tags.get("addr:street"),
        tags.get("addr:suburb") or tags.get("addr:neighbourhood"),
        tags.get("addr:city"),
    ]
    joined = ", ".join(p for p in parts if p)
    return joined or None


def find_blood_banks(
    lat: float, lon: float, radius_km: float = 15.0, limit: int = 25
) -> List[dict]:
    """
    Return blood banks within radius_km of (lat, lon), nearest first.
    On any Overpass error returns an empty list (caller treats it as "none found").
    """
    radius_m = int(max(1.0, min(radius_km, 50.0)) * 1000)
    cache_key = (round(lat, 2), round(lon, 2), radius_m)
    now = time.time()

    cached = _CACHE.get(cache_key)
    if cached and now - cached[0] < _CACHE_TTL_SECONDS:
        return cached[1]

    query = _build_query(lat, lon, radius_m)
    data = None
    for endpoint in _OVERPASS_ENDPOINTS:
        try:
            resp = httpx.post(
                endpoint, data={"data": query}, headers=_HEADERS, timeout=25.0
            )
            if resp.status_code == 200:
                data = resp.json()
                break
        except Exception:
            continue

    if not data:
        # Cache the failure briefly too, so a down Overpass doesn't block posts.
        _CACHE[cache_key] = (now, [])
        return []

    results: List[dict] = []
    for el in data.get("elements", []):
        tags = el.get("tags", {}) or {}
        name = tags.get("name") or tags.get("operator") or "Blood bank"
        if el.get("type") == "node":
            blat, blon = el.get("lat"), el.get("lon")
        else:  # way / relation -> use computed center
            center = el.get("center") or {}
            blat, blon = center.get("lat"), center.get("lon")
        if blat is None or blon is None:
            continue
        results.append(
            {
                "id": f"{el.get('type')}/{el.get('id')}",
                "name": name,
                "latitude": float(blat),
                "longitude": float(blon),
                "address": _address(tags),
                "phone": tags.get("phone") or tags.get("contact:phone"),
                "distance_km": round(_haversine(lat, lon, float(blat), float(blon)), 2),
            }
        )

    # De-duplicate by name+rounded location, then sort by distance.
    seen = set()
    unique = []
    for r in sorted(results, key=lambda x: x["distance_km"]):
        key = (r["name"], round(r["latitude"], 4), round(r["longitude"], 4))
        if key in seen:
            continue
        seen.add(key)
        unique.append(r)

    unique = unique[:limit]
    _CACHE[cache_key] = (now, unique)
    return unique

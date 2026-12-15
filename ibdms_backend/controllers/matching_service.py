"""
Enterprise Matching Service
===========================
Location-aware donor discovery with:
  • Bounding-box pre-filter + Haversine refinement
  • Auto-expanding radius (+5 km steps from 5 → 50 km)
  • Strict self-exclusion by JWT user id
  • Two-stage privacy DTO serialization
  • DonorMatchResponse consent record sync
"""

from __future__ import annotations

import math
from datetime import datetime, timedelta
from typing import Iterable, List, Optional, Sequence, Tuple

from sqlalchemy.orm import Session
from sqlalchemy.exc import SQLAlchemyError

from controllers.matching_engine import (
    cooldown_block_reason,
    lock_block_reason,
    calculate_haversine_distance,
    process_matching_pipeline,
)
from controllers.blood_compatibility import is_donor_compatible
from models.match import DonorMatchResponse
from models.request import BloodRequest
from models.user import User
from schemas.match_schema import (
    AuthorizedDonorDTO,
    DiscoveryDonorDTO,
    DiscoveryRequestDTO,
    MatchOverviewDTO,
    TrustDTO,
)
from controllers.trust_service import trust_for_donor, trust_from_count

# ── Radius policy (5 km start, +5 km every 2 min, max 50 km) ─────────────────
INITIAL_RADIUS_KM: float = 5.0
STEP_KM: float = 5.0
MAX_RADIUS_KM: float = 50.0

# A donor has this long to accept / decline before the invitation expires.
DONOR_RESPONSE_SECONDS: int = 60


def respond_seconds_left(match: Optional[DonorMatchResponse]) -> Optional[int]:
    """Seconds the donor still has to answer a FOUND invitation (None when not pending)."""
    if match is None or match.status != "FOUND" or match.expires_at is None:
        return None
    return max(0, int((match.expires_at - datetime.utcnow()).total_seconds()))


def expire_stale_matches(db: Session) -> int:
    """
    FOUND -> EXPIRED when the donor ran out of time or the request is no longer
    Pending (fulfilled / cancelled / unfulfilled). Caller commits.
    A timed-out invitation keeps its expires_at, which bars that donor from
    taking the same request afterwards.
    """
    now = datetime.utcnow()
    expired = 0
    rows = (
        db.query(DonorMatchResponse, BloodRequest)
        .join(BloodRequest, DonorMatchResponse.request_id == BloodRequest.request_id)
        .filter(DonorMatchResponse.status == "FOUND")
        .all()
    )
    for match, req in rows:
        timed_out = match.expires_at is not None and match.expires_at <= now
        if timed_out or req.status != "Pending":
            match.status = "EXPIRED"
            if not timed_out:
                match.expires_at = None
            match.updated_at = now
            expired += 1
    return expired


def bounding_box(
    lat: float, lon: float, radius_km: float
) -> Tuple[float, float, float, float]:
    """Approximate lat/lon bounds before Haversine (1° lat ≈ 111 km)."""
    lat_delta = radius_km / 111.0
    cos_lat = max(math.cos(math.radians(lat)), 0.01)
    lon_delta = radius_km / (111.0 * cos_lat)
    return (
        lat - lat_delta,
        lat + lat_delta,
        lon - lon_delta,
        lon + lon_delta,
    )


def next_radius_tier(current_km: float) -> float:
    """Next escalation step: +5 km up to the 50 km ceiling."""
    return min(float(current_km) + STEP_KM, MAX_RADIUS_KM)


def distance_label(km: float) -> str:
    """Google-Maps style: metres under 1 km (nearest 10 m), then km."""
    metres = max(10, int(round(km * 100)) * 10)
    if metres < 1000:
        return f"{metres} m away"
    if round(km, 1) < 10:
        return f"{km:.1f} km away"
    return f"{round(km)} km away"


def donor_alias(full_name: str) -> str:
    parts = (full_name or "Donor").strip().split()
    if not parts:
        return "Donor"
    if len(parts) == 1:
        return parts[0]
    return f"{parts[0]} {parts[-1][0]}."


def search_donors_at_radius(
    db: Session,
    req_lat: float,
    req_lon: float,
    blood_group: str,
    radius_km: float,
    exclude_user_ids: Optional[Sequence[int]] = None,
    searcher_user_id: Optional[int] = None,
) -> List[dict]:
    """Search at exactly one radius — escalation is handled by the background worker."""
    try:
        sid = searcher_user_id
        if sid is None and exclude_user_ids and len(exclude_user_ids) == 1:
            sid = int(list(exclude_user_ids)[0])
        return process_matching_pipeline(
            db,
            req_lat,
            req_lon,
            blood_group,
            radius_km,
            exclude_user_ids=list(exclude_user_ids or []),
            searcher_user_id=sid,
        )
    except SQLAlchemyError:
        return []


def push_found_ws_events(
    db: Session,
    request: BloodRequest,
    newly_found: List[DonorMatchResponse],
    donor_lookup: dict,
) -> None:
    """
    Instant WebSocket alert to each invited DONOR the moment FOUND rows are
    flushed. The recipient gets nothing here: an alert is not a found donor.
    They are pushed `match_accepted` only when a donor accepts.
    """
    if not newly_found:
        return
    from controllers.ws_hub import hub

    for match in newly_found:
        donor_data = donor_lookup.get(match.donor_user_id, {})
        dto = to_discovery_donor(donor_data, match)
        payload = dto.model_dump() if hasattr(dto, "model_dump") else dto.dict()
        hub.enqueue(
            match.donor_user_id,
            {
                "type": "donor_match",
                "status": "FOUND",
                "request_id": request.request_id,
                "match_id": match.match_id,
                "blood_group": request.blood_group_needed,
                "can_donate": is_donor_compatible(
                    donor_data.get("blood_group"), request.blood_group_needed
                ),
                "distance_km": float(match.distance_km),
                "match_data": payload,
            },
        )


def search_donors_auto_expand(
    db: Session,
    req_lat: float,
    req_lon: float,
    blood_group: str,
    exclude_user_ids: Optional[Sequence[int]] = None,
    tiers: Optional[Sequence[float]] = None,
) -> Tuple[List[dict], float]:
    """
    Legacy helper — searches only at the first tier supplied (default: current
    INITIAL_RADIUS_KM). Does NOT jump to 25/50 km instantly.
    """
    radius = float((tiers or [INITIAL_RADIUS_KM])[0])
    matched = search_donors_at_radius(
        db, req_lat, req_lon, blood_group, radius, exclude_user_ids
    )
    return matched, radius


def sync_match_records(
    db: Session,
    request_id: int,
    matched_donors: Iterable[dict],
) -> tuple[List[DonorMatchResponse], List[DonorMatchResponse]]:
    """
    Upsert FOUND rows for newly discovered donors.
    Returns (all_touched_records, newly_created_records).
    """
    from controllers.matching_engine import _dbg

    records: List[DonorMatchResponse] = []
    newly_found: List[DonorMatchResponse] = []
    matched_list = list(matched_donors)
    _dbg(
        f"sync_match_records request_id={request_id} "
        f"incoming_matched_donors={len(matched_list)}"
    )
    for donor in matched_list:
        uid = donor.get("user_id")
        if uid is None:
            _dbg(f"  skip row: missing user_id in {donor}")
            continue
        existing = (
            db.query(DonorMatchResponse)
            .filter(
                DonorMatchResponse.request_id == request_id,
                DonorMatchResponse.donor_user_id == uid,
            )
            .first()
        )
        if existing:
            if existing.status in ("FOUND", "CONTINUED_SEARCH"):
                existing.distance_km = donor.get("distance_km", existing.distance_km)
            _dbg(
                f"  existing match_id={existing.match_id} donor_user_id={uid} "
                f"status={existing.status} (no new notification)"
            )
            records.append(existing)
            continue
        row = DonorMatchResponse(
            request_id=request_id,
            donor_user_id=uid,
            status="FOUND",
            distance_km=float(donor.get("distance_km", 0)),
            expires_at=datetime.utcnow() + timedelta(seconds=DONOR_RESPONSE_SECONDS),
        )
        db.add(row)
        records.append(row)
        newly_found.append(row)
        _dbg(
            f"  NEW FOUND row donor_user_id={uid} "
            f"distance={donor.get('distance_km')} km → will notify"
        )
    try:
        db.flush()
        for row in newly_found:
            _dbg(f"  flushed match_id={row.match_id} status={row.status}")
    except SQLAlchemyError as exc:
        _dbg(f"sync_match_records FLUSH FAILED: {exc}")
        db.rollback()
        return [], []
    _dbg(
        f"sync_match_records done: total={len(records)} newly_found={len(newly_found)}"
    )
    return records, newly_found


def is_exchange(db: Session, donor_user_id: int, req: BloodRequest) -> bool:
    """
    True when the donor's blood must not go to this patient. They may still help
    as a replacement donor: the blood bank takes their donation and decides what,
    if anything, it issues for the patient.
    """
    user = db.query(User).filter(User.user_id == donor_user_id).first()
    return not is_donor_compatible(
        user.blood_group if user else None, req.blood_group_needed
    )


def count_secured_matches(db: Session, request_id: int) -> int:
    """
    Units that count towards closing a request: compatible pledges, plus any
    confirmed donation. An unconfirmed replacement offer never stops the search.
    """
    req = db.query(BloodRequest).filter(BloodRequest.request_id == request_id).first()
    rows = (
        db.query(DonorMatchResponse)
        .filter(
            DonorMatchResponse.request_id == request_id,
            DonorMatchResponse.status.in_(("ACCEPTED", "COMPLETED")),
        )
        .all()
    )
    return sum(
        1 for m in rows
        if m.status == "COMPLETED" or not is_exchange(db, m.donor_user_id, req)
    )


def count_exchange_pledges(db: Session, request_id: int) -> int:
    """Replacement offers accepted but not yet donated."""
    req = db.query(BloodRequest).filter(BloodRequest.request_id == request_id).first()
    rows = (
        db.query(DonorMatchResponse)
        .filter(
            DonorMatchResponse.request_id == request_id,
            DonorMatchResponse.status == "ACCEPTED",
        )
        .all()
    )
    return sum(1 for m in rows if is_exchange(db, m.donor_user_id, req))


def count_accepted_matches(db: Session, request_id: int) -> int:
    return (
        db.query(DonorMatchResponse)
        .filter(
            DonorMatchResponse.request_id == request_id,
            DonorMatchResponse.status.in_(("ACCEPTED", "COMPLETED")),
        )
        .count()
    )


def to_discovery_donor(
    donor: dict,
    match: Optional[DonorMatchResponse] = None,
    trust: Optional[dict] = None,
) -> DiscoveryDonorDTO:
    status = match.status if match else donor.get("status", "FOUND")
    dist = float(donor.get("distance_km", match.distance_km if match else 0))
    return DiscoveryDonorDTO(
        match_id=match.match_id if match else donor.get("match_id", 0),
        donor_alias=donor_alias(donor.get("name", "Donor")),
        blood_group=donor.get("blood_group", ""),
        distance_km=dist,
        distance_label=distance_label(dist),
        status=status,
        requires_decision=False,
        respond_seconds_left=respond_seconds_left(match),
        trust=TrustDTO(**trust) if trust else None,
    )


def to_match_overview(
    match: DonorMatchResponse,
    request: BloodRequest,
    donor_name: str = "Donor",
    trust: Optional[dict] = None,
) -> MatchOverviewDTO:
    dist = float(match.distance_km)
    return MatchOverviewDTO(
        match_id=match.match_id,
        request_id=match.request_id,
        donor_alias=donor_alias(donor_name),
        blood_group=request.blood_group_needed,
        distance_km=dist,
        distance_label=distance_label(dist),
        status=match.status,
        requires_decision=False,
        respond_seconds_left=respond_seconds_left(match),
        trust=TrustDTO(**trust) if trust else None,
    )


def to_authorized_donor(
    db: Session,
    match: DonorMatchResponse,
    request: BloodRequest,
) -> Optional[AuthorizedDonorDTO]:
    if match.status not in ("ACCEPTED", "COMPLETED"):
        return None
    user = db.query(User).filter(User.user_id == match.donor_user_id).first()
    if not user:
        return None
    from models.donor import DonorProfile

    profile = (
        db.query(DonorProfile)
        .filter(DonorProfile.user_id == match.donor_user_id)
        .first()
    )

    # Donor's current stored GPS (kept live by the Alerts screen). Recompute the
    # distance from it so the recipient sees an accurate figure, not a stale one.
    donor_lat = float(profile.gps_latitude) if profile and profile.gps_latitude is not None else None
    donor_lon = float(profile.gps_longitude) if profile and profile.gps_longitude is not None else None
    distance = float(match.distance_km)
    if donor_lat is not None and donor_lon is not None:
        distance = round(
            calculate_haversine_distance(
                float(request.request_latitude),
                float(request.request_longitude),
                donor_lat,
                donor_lon,
            ),
            2,
        )

    return AuthorizedDonorDTO(
        match_id=match.match_id,
        donor_alias=donor_alias(user.full_name),
        blood_group=profile.blood_group if profile else (user.blood_group or ""),
        distance_km=distance,
        status=match.status,
        full_name=user.full_name,
        phone=user.phone_number or None,
        email=user.email or None,
        request_latitude=float(request.request_latitude),
        request_longitude=float(request.request_longitude),
        donor_latitude=donor_lat,
        donor_longitude=donor_lon,
        meeting_bank_name=request.meeting_bank_name,
        meeting_bank_lat=(
            float(request.meeting_bank_lat)
            if request.meeting_bank_lat is not None
            else None
        ),
        meeting_bank_lon=(
            float(request.meeting_bank_lon)
            if request.meeting_bank_lon is not None
            else None
        ),
        donation_code=match.donation_code,
        exchange=is_exchange(db, match.donor_user_id, request),
        trust=TrustDTO(
            **(
                trust_for_donor(db, profile.donor_id)
                if profile
                else trust_from_count(0)
            )
        ),
    )


def build_discovery_request(
    req: BloodRequest,
    distance_km: float,
    match: Optional[DonorMatchResponse] = None,
    can_donate: bool = True,
) -> DiscoveryRequestDTO:
    return DiscoveryRequestDTO(
        can_donate=can_donate,
        request_id=req.request_id,
        blood_group_needed=req.blood_group_needed,
        units_required=req.units_required,
        urgency_level=req.urgency_level,
        distance_km=round(distance_km, 2),
        distance_label=distance_label(distance_km),
        status=req.status,
        match_id=match.match_id if match else None,
        match_status=match.status if match else None,
        respond_seconds_left=respond_seconds_left(match),
    )


# A donor who opens the list just too late is shown, for this long, that the
# invitation ended instead of an empty screen.
CLOSED_INVITE_MINUTES: int = 2


def _own_invitations(db: Session, donor_user_id: int) -> List[tuple]:
    """(match, request) pairs this donor was invited to and should still see."""
    now = datetime.utcnow()
    rows = (
        db.query(DonorMatchResponse, BloodRequest)
        .join(BloodRequest, DonorMatchResponse.request_id == BloodRequest.request_id)
        .filter(
            DonorMatchResponse.donor_user_id == donor_user_id,
            BloodRequest.recipient_user_id != donor_user_id,
            DonorMatchResponse.status.in_(("FOUND", "ACCEPTED", "EXPIRED")),
        )
        .order_by(DonorMatchResponse.match_id.desc())
        .limit(50)
        .all()
    )
    recent = now - timedelta(minutes=CLOSED_INVITE_MINUTES)
    keep = []
    for match, req in rows:
        if match.status == "FOUND":
            live = req.status == "Pending" and (match.expires_at is None or match.expires_at > now)
        elif match.status == "ACCEPTED":
            live = req.status in ("Pending", "Fulfilled")
        elif req.status == "Cancelled":
            live = False  # the patient called it off: remove it at once
        else:
            live = bool(match.updated_at) and recent <= match.updated_at <= now + timedelta(minutes=1)
        if live:
            keep.append((match, req))
    return keep


def find_nearby_requests_for_donor(
    db: Session,
    donor_lat: float,
    donor_lon: float,
    donor_user_id: int,
    radius_km: float = MAX_RADIUS_KM,
) -> List[DiscoveryRequestDTO]:
    """
    The donor's invitations, wherever the phone says it is now, then other
    pending requests within radius. Never includes the donor's own requests.
    """
    if not _valid_coords(donor_lat, donor_lon):
        return []

    from models.donor import DonorProfile

    donor_profile = (
        db.query(DonorProfile)
        .filter(DonorProfile.user_id == donor_user_id)
        .first()
    )
    if donor_profile and (
        lock_block_reason(donor_profile) or cooldown_block_reason(donor_profile)
    ):
        return []
    min_lat, max_lat, min_lon, max_lon = bounding_box(
        donor_lat, donor_lon, radius_km
    )
    try:
        pending = (
            db.query(BloodRequest)
            .filter(
                BloodRequest.status == "Pending",
                BloodRequest.recipient_user_id != donor_user_id,
                BloodRequest.request_latitude >= min_lat,
                BloodRequest.request_latitude <= max_lat,
                BloodRequest.request_longitude >= min_lon,
                BloodRequest.request_longitude <= max_lon,
            )
            .order_by(BloodRequest.created_at.desc())
            .limit(100)
            .all()
        )
    except SQLAlchemyError:
        return []

    def can_give(req) -> bool:
        return donor_profile is None or is_donor_compatible(
            donor_profile.blood_group, req.blood_group_needed
        )

    results: List[DiscoveryRequestDTO] = []
    invited = _own_invitations(db, donor_user_id)
    for match, req in invited:
        dist = calculate_haversine_distance(
            donor_lat, donor_lon,
            float(req.request_latitude), float(req.request_longitude),
        )
        results.append(build_discovery_request(req, dist, match, can_give(req)))
    listed = {req.request_id for _, req in invited}

    for req in pending:
        if req.request_id in listed:
            continue
        dist = calculate_haversine_distance(
            donor_lat,
            donor_lon,
            float(req.request_latitude),
            float(req.request_longitude),
        )
        if dist > min(radius_km, float(req.current_radius_km or INITIAL_RADIUS_KM)):
            continue
        match = (
            db.query(DonorMatchResponse)
            .filter(
                DonorMatchResponse.request_id == req.request_id,
                DonorMatchResponse.donor_user_id == donor_user_id,
            )
            .first()
        )
        # Every blood group sees the request; only compatible donors may accept.
        results.append(build_discovery_request(req, dist, match, can_give(req)))

    # A closed invitation only explains an otherwise empty list: the newest one.
    live = [r for r in results if r.match_status != "EXPIRED"]
    results = live or sorted(results, key=lambda r: r.match_id or 0, reverse=True)[:1]
    results.sort(key=lambda x: x.distance_km)
    return results


def _valid_coords(lat: float, lon: float) -> bool:
    return (
        lat is not None
        and lon is not None
        and math.isfinite(lat)
        and math.isfinite(lon)
        and -90 <= lat <= 90
        and -180 <= lon <= 180
    )


def assert_request_owner(req: BloodRequest, user_id: int) -> None:
    from fastapi import HTTPException, status

    if req.recipient_user_id != user_id:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="You do not have access to this request.",
        )


def get_request_or_404(db: Session, request_id: int) -> BloodRequest:
    from fastapi import HTTPException, status

    req = db.query(BloodRequest).filter(BloodRequest.request_id == request_id).first()
    if not req:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Blood request not found.")
    return req

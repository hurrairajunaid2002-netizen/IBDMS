"""
Haversine Matching Engine
=========================
Bounding-box pre-filter + exact Haversine refinement (R = 6371 km).
Self-exclusion via exclude_user_ids (JWT user isolation).
"""

import math
import os
import traceback
from datetime import datetime, timedelta
from typing import List, Optional, Sequence, Tuple

from sqlalchemy.orm import Session

from controllers.blood_compatibility import (
    compatible_donor_groups,
    is_donor_compatible,
    normalize_blood_group,
)
from models.donor import DonorProfile
from models.match import DonorMatchResponse
from models.request import BloodRequest
import models.history  # noqa: F401  (adds DonorProfile.last_donation_date)
from models.user import User

DONATION_DEFERRAL_DAYS = 56
SCREENING_VALID_DAYS = 90
MIN_DONOR_AGE = 18
DONOR_AGE_LIMIT = 50  # donors aged this or older cannot donate
MAX_DONOR_AGE = DONOR_AGE_LIMIT - 1
EARTH_RADIUS_KM = 6371.0
MATCH_DEBUG = os.getenv("IBDMS_MATCH_DEBUG", "1").lower() not in ("0", "false", "no")


def donor_age_years(dob) -> Optional[int]:
    """Whole years of age from a date of birth, or None if dob is missing."""
    if not dob:
        return None
    today = datetime.utcnow().date()
    return today.year - dob.year - ((today.month, today.day) < (dob.month, dob.day))


def age_block_reason(dob) -> Optional[str]:
    """Why this date of birth bars donation, or None if the age is allowed."""
    age = donor_age_years(dob)
    if age is None or MIN_DONOR_AGE <= age <= MAX_DONOR_AGE:
        return None
    if age < MIN_DONOR_AGE:
        return f"You must be at least {MIN_DONOR_AGE} years old to donate blood."
    return (
        f"You are not eligible to donate blood: donors aged {DONOR_AGE_LIMIT} "
        f"or above cannot donate. You can still request blood."
    )


def screening_is_current(donor) -> bool:
    """A questionnaire pass lasts SCREENING_VALID_DAYS and ends at each donation."""
    if not donor.screened_on:
        return False
    if (datetime.utcnow().date() - donor.screened_on).days >= SCREENING_VALID_DAYS:
        return False
    last = donor.last_donation_date
    return not last or donor.screened_on > last


def lock_block_reason(donor) -> Optional[str]:
    """Why age or an administrative lock bars this donor, or None."""
    reason = age_block_reason(donor.dob)
    if reason:
        return reason
    if donor.is_locked:
        until = donor.lock_expiry_date
        if until is None or until > datetime.utcnow().date():
            suffix = f" until {until.isoformat()}" if until else ""
            return f"Your donor account has been locked by an administrator{suffix}."
    return None


def cooldown_block_reason(donor) -> Optional[str]:
    """Message for a donor still inside the post-donation rest, or None."""
    cooldown = get_donor_cooldown(donor)
    if not cooldown["is_in_cooldown"]:
        return None
    return (
        "Donation Temporarily Restricted: thank you for your previous donation! "
        f"You are currently in your {DONATION_DEFERRAL_DAYS}-day recovery period. "
        f"You can donate blood again in {cooldown['days_remaining']} days."
    )


def donation_block_reason(donor) -> Optional[str]:
    """Every standing reason a donor cannot commit to a new donation."""
    reason = lock_block_reason(donor) or cooldown_block_reason(donor)
    if reason:
        return reason
    if not screening_is_current(donor):
        return "Complete the donor eligibility questionnaire before donating."
    return None


def withdraw_donor_matches(db: Session, donor_user_id: int, include_accepted: bool) -> None:
    """
    Close a donor's open invitations. With include_accepted, accepted pledges are
    withdrawn too and any request that depended on them goes back to searching.
    A withdrawn pledge keeps its donation_code, which is how the alert feed tells
    it apart from an invitation that merely timed out.
    """
    statuses = ["FOUND", "ACCEPTED"] if include_accepted else ["FOUND"]
    rows = (
        db.query(DonorMatchResponse)
        .filter(
            DonorMatchResponse.donor_user_id == donor_user_id,
            DonorMatchResponse.status.in_(statuses),
        )
        .all()
    )
    for match in rows:
        was_accepted = match.status == "ACCEPTED"
        match.status = "EXPIRED"
        match.expires_at = None
        match.updated_at = datetime.utcnow()
        if not was_accepted:
            continue
        req = (
            db.query(BloodRequest)
            .filter(BloodRequest.request_id == match.request_id)
            .first()
        )
        if req and req.status == "Fulfilled":
            req.status = "Pending"
            req.closed_at = None
            req.current_radius_km = 5.0
            req.search_updated_at = None
    db.flush()


def sync_age_lock(db: Session, donor: DonorProfile) -> bool:
    """
    Permanently lock a donor who has reached the age limit and withdraw their
    invitations and pledges. Under-age donors are not locked, since they will
    become eligible. Returns True if anything changed; the caller commits.
    """
    age = donor_age_years(donor.dob)
    if age is None or age < DONOR_AGE_LIMIT:
        return False
    if (
        donor.is_locked
        and donor.availability_status == "Locked"
        and donor.lock_expiry_date is None
    ):
        return False
    donor.availability_status = "Locked"
    donor.is_locked = True
    donor.lock_expiry_date = None  # no expiry: age never decreases
    withdraw_donor_matches(db, donor.user_id, include_accepted=True)
    return True


def sweep_overage_pledges(db: Session) -> int:
    """
    Lock donors who reached the age limit while holding an accepted pledge, so
    the recipient is not left waiting on someone who never opens the app.
    Returns the number of donors locked; the caller commits.
    """
    donors = (
        db.query(DonorProfile)
        .join(DonorMatchResponse, DonorMatchResponse.donor_user_id == DonorProfile.user_id)
        .filter(DonorMatchResponse.status == "ACCEPTED")
        .distinct()
        .all()
    )
    return sum(1 for donor in donors if sync_age_lock(db, donor))


def refresh_donor_state(db: Session, donor: DonorProfile) -> bool:
    """Apply time-based changes: age lock, and release of a lapsed admin lock."""
    if sync_age_lock(db, donor):
        return True
    if (
        donor.is_locked
        and donor.lock_expiry_date
        and donor.lock_expiry_date <= datetime.utcnow().date()
    ):
        donor.is_locked = False
        donor.lock_expiry_date = None
        donor.availability_status = "Inactive"
        return True
    return False


def _dbg(msg: str) -> None:
    if MATCH_DEBUG:
        print(f"[MATCH-DEBUG] {msg}", flush=True)


def _critical(user_id: object, msg: str) -> None:
    print(f"[CRITICAL DEBUG] User {user_id} {msg}", flush=True)


def parse_coords(
    lat: object,
    lon: object,
    user_id: object = "?",
    role: str = "user",
) -> Optional[Tuple[float, float]]:
    """
    Return (lat, lon) or None if missing / 0.0 / invalid.
    Never raises — excludes bad rows without crashing the pipeline.
    """
    if lat is None or lon is None or lat == "" or lon == "":
        _critical(user_id, f"has empty/null {role} location coordinates!")
        return None
    try:
        lat_f = float(lat)
        lon_f = float(lon)
    except (TypeError, ValueError):
        _critical(user_id, f"has non-numeric {role} coordinates ({lat!r}, {lon!r})!")
        return None
    if not math.isfinite(lat_f) or not math.isfinite(lon_f):
        _critical(user_id, f"has non-finite {role} coordinates ({lat_f}, {lon_f})!")
        return None
    if abs(lat_f) < 0.0001 and abs(lon_f) < 0.0001:
        _critical(user_id, "has empty/0.0 location coordinates!")
        return None
    if not (-90 <= lat_f <= 90 and -180 <= lon_f <= 180):
        _critical(user_id, f"has out-of-range {role} coordinates ({lat_f}, {lon_f})!")
        return None
    return lat_f, lon_f


def calculate_haversine_distance(
    lat1: float, lon1: float, lat2: float, lon2: float
) -> float:
    """Great-circle distance in kilometres (Earth radius = 6371 km)."""
    dlat = math.radians(lat2 - lat1)
    dlon = math.radians(lon2 - lon1)
    a = (
        math.sin(dlat / 2) ** 2
        + math.cos(math.radians(lat1))
        * math.cos(math.radians(lat2))
        * math.sin(dlon / 2) ** 2
    )
    c = 2 * math.atan2(math.sqrt(a), math.sqrt(max(0.0, 1 - a)))
    return EARTH_RADIUS_KM * c


def log_distance_pair(
    searcher_user_id: object,
    req_lat: float,
    req_lon: float,
    donor_user_id: object,
    d_lat: float,
    d_lon: float,
) -> float:
    """Log exact distance in metres; return distance in km."""
    dist_km = calculate_haversine_distance(req_lat, req_lon, d_lat, d_lon)
    dist_m = dist_km * 1000.0
    print(
        f"[MATCH-DEBUG] Searcher user_id={searcher_user_id} coords=({req_lat:.6f}, {req_lon:.6f}) | "
        f"Donor user_id={donor_user_id} coords=({d_lat:.6f}, {d_lon:.6f}) | "
        f"distance={dist_m:.1f} m ({dist_km:.4f} km)",
        flush=True,
    )
    return dist_km


execute_haversine = calculate_haversine_distance


def _bounding_box(lat: float, lon: float, radius_km: float) -> tuple:
    lat_delta = radius_km / 111.0
    cos_lat = max(math.cos(math.radians(lat)), 0.01)
    lon_delta = radius_km / (111.0 * cos_lat)
    return (
        lat - lat_delta,
        lat + lat_delta,
        lon - lon_delta,
        lon + lon_delta,
    )


def _availability_is_active(status: object) -> bool:
    return str(status or "").strip().lower() == "active"


def process_matching_pipeline(
    db: Session,
    req_lat: float,
    req_lon: float,
    blood_group: str,
    search_radius: float,
    exclude_user_ids: Optional[Sequence[int]] = None,
    searcher_user_id: Optional[int] = None,
) -> list:
    """
    Find compatible, eligible donors within search_radius kilometres.
    Uses medically accurate ABO/Rh compatibility (not exact blood-type match).
    """
    recipient_blood = normalize_blood_group(blood_group)
    if not recipient_blood:
        _dbg(f"ABORT: invalid recipient blood group {blood_group!r}")
        return []

    donor_types = compatible_donor_groups(recipient_blood)
    _dbg("=" * 72)
    _dbg(
        f"PIPELINE START recipient={recipient_blood} "
        f"compatible_donors={donor_types} radius={search_radius} km "
        f"searcher_user_id={searcher_user_id}"
    )

    req_coords = parse_coords(req_lat, req_lon, searcher_user_id, role="searcher")
    if req_coords is None:
        _dbg("ABORT: searcher coordinates invalid")
        return []
    req_lat, req_lon = req_coords

    if not math.isfinite(search_radius) or search_radius <= 0:
        _dbg("ABORT: invalid search radius")
        return []

    exclude = {int(x) for x in (exclude_user_ids or [])}
    _dbg(f"Self-exclude user_ids (request owner only): {sorted(exclude) or '(none)'}")

    min_lat, max_lat, min_lon, max_lon = _bounding_box(req_lat, req_lon, search_radius)

    cooldown_gate = (
        datetime.utcnow() - timedelta(days=DONATION_DEFERRAL_DAYS)
    ).date()

    try:
        all_with_users = (
            db.query(DonorProfile, User)
            .join(User, DonorProfile.user_id == User.user_id)
            .all()
        )
    except Exception as exc:
        _dbg(f"FATAL: could not load donor profiles — {exc}")
        traceback.print_exc()
        return []

    _dbg(f"Total donor profiles in DB (before distance filter): {len(all_with_users)}")

    for donor, user in all_with_users:
        donor_coords = parse_coords(
            donor.gps_latitude,
            donor.gps_longitude,
            user.user_id,
            role="donor",
        )
        dist_km: Optional[float] = None
        if donor_coords is not None:
            d_lat, d_lon = donor_coords
            dist_km = log_distance_pair(
                searcher_user_id,
                req_lat,
                req_lon,
                user.user_id,
                d_lat,
                d_lon,
            )

        reasons: List[str] = []
        if user.user_id in exclude:
            reasons.append("SELF-EXCLUDED (request owner)")
        if not is_donor_compatible(donor.blood_group, recipient_blood):
            reasons.append(
                f"blood incompatible (donor={donor.blood_group!r}, "
                f"recipient={recipient_blood!r}, need one of {donor_types})"
            )
        if not _availability_is_active(donor.availability_status):
            reasons.append(f"availability={donor.availability_status!r} (need Active)")
        if donor_coords is None:
            reasons.append("invalid/missing GPS (excluded)")
        elif dist_km is not None and dist_km > search_radius:
            reasons.append(f"outside radius ({dist_km * 1000:.0f} m > {search_radius * 1000:.0f} m)")
        if donor.last_donation_date and donor.last_donation_date > cooldown_gate:
            reasons.append(f"{DONATION_DEFERRAL_DAYS}-day cooldown")
        blocked = donation_block_reason(donor)
        if blocked:
            reasons.append(blocked)

        verdict = "✓ ELIGIBLE" if not reasons else "✗ " + "; ".join(reasons)
        _dbg(f"  donor user_id={user.user_id} name={user.full_name!r} → {verdict}")

    # ── SQL bbox + blood pre-filter ───────────────────────────────────────────
    try:
        query = (
            db.query(DonorProfile, User)
            .join(User, DonorProfile.user_id == User.user_id)
            .filter(
                DonorProfile.blood_group.in_(donor_types),
                DonorProfile.gps_latitude.isnot(None),
                DonorProfile.gps_longitude.isnot(None),
                DonorProfile.gps_latitude >= min_lat,
                DonorProfile.gps_latitude <= max_lat,
                DonorProfile.gps_longitude >= min_lon,
                DonorProfile.gps_longitude <= max_lon,
            )
        )
        if exclude:
            query = query.filter(~User.user_id.in_(exclude))
        candidate_pool = [
            (d, u)
            for d, u in query.all()
            if _availability_is_active(d.availability_status)
            and is_donor_compatible(d.blood_group, recipient_blood)
        ]
    except Exception as exc:
        _dbg(f"FATAL: bbox SQL query failed — {exc}")
        traceback.print_exc()
        return []

    _dbg(f"After SQL bbox+blood filter: {len(candidate_pool)} candidate(s)")

    matched_cohort: List[dict] = []
    for donor, user in candidate_pool:
        if user.user_id in exclude:
            continue
        if donor.last_donation_date and donor.last_donation_date > cooldown_gate:
            continue
        if donation_block_reason(donor):
            continue

        donor_coords = parse_coords(
            donor.gps_latitude,
            donor.gps_longitude,
            user.user_id,
            role="donor",
        )
        if donor_coords is None:
            continue
        d_lat, d_lon = donor_coords

        distance = log_distance_pair(
            searcher_user_id,
            req_lat,
            req_lon,
            user.user_id,
            d_lat,
            d_lon,
        )
        if distance <= search_radius:
            matched_cohort.append(
                {
                    "donor_id": donor.donor_id,
                    "user_id": user.user_id,
                    "name": user.full_name,
                    "phone": user.phone_number,
                    "email": user.email,
                    "blood_group": donor.blood_group,
                    "distance_km": round(distance, 2),
                    "fcm_token": user.fcm_token,
                    "donor_latitude": d_lat,
                    "donor_longitude": d_lon,
                }
            )
            _dbg(f"  ✓ MATCHED user_id={user.user_id} at {distance * 1000:.1f} m")

    matched_cohort.sort(key=lambda x: x["distance_km"])
    _dbg(f"PIPELINE END → {len(matched_cohort)} donor(s) matched")
    _dbg("=" * 72)
    return matched_cohort


def get_donor_cooldown(donor: DonorProfile) -> dict:
    if not donor.last_donation_date:
        return {"is_in_cooldown": False, "days_remaining": 0}

    today = datetime.utcnow().date()
    delta = max(0, (today - donor.last_donation_date).days)
    days_remaining = max(0, DONATION_DEFERRAL_DAYS - delta)
    eligible_date = donor.last_donation_date + timedelta(days=DONATION_DEFERRAL_DAYS)

    return {
        "is_in_cooldown": days_remaining > 0,
        "days_remaining": days_remaining,
        "last_donation_date": donor.last_donation_date.isoformat(),
        "eligible_date": eligible_date.isoformat(),
    }

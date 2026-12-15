from datetime import datetime
from fastapi import APIRouter, Depends, HTTPException, status
from sqlalchemy.orm import Session
from pydantic import BaseModel, Field
from typing import Optional

from config.database import get_db
from controllers.matching_service import is_exchange
from middleware.auth_guard import get_current_user
from models.donor import DonorProfile
from models.history import DonorDonationHistory
from controllers.trust_service import (
    COUNTED_METHODS,
    trust_for_donor,
    trust_from_count,
)
from models.request import BloodRequest
from models.user import User

router = APIRouter(prefix="/api/donor", tags=["Donor Profile Management"])


# ── Schemas ───────────────────────────────────────────────────────────────────

class AvailabilityUpdateSchema(BaseModel):
    status: str  # "Active" or "Inactive"


class DonorEnrollSchema(BaseModel):
    """Fields required to self-enrol any authenticated user as a donor volunteer.

    Enrolment is gated by a mandatory medical-eligibility questionnaire. The
    frontend collects the answers (pulled from the chatbot's criteria flow) and
    submits them here; the server re-validates so an ineligible user can never
    enter the active matching pool, even if the client-side check is bypassed.
    """
    blood_group: str = Field(..., max_length=5)
    weight_kg: float = Field(..., ge=30.0, le=250.0)
    dob: str = Field(..., description="YYYY-MM-DD")
    gender: Optional[str] = Field(None, description="Male or Female")
    gps_latitude: float = 24.8607
    gps_longitude: float = 67.0011

    # ── Critical eligibility criteria (all MUST be satisfied) ──────────────────
    age: Optional[int] = Field(
        None, description="Ignored: the server derives age from dob"
    )
    donated_recently: bool = Field(
        ..., description="Donated whole blood within the deferral window"
    )
    recent_illness: bool = Field(
        ..., description="Fever / cold / active infection in the past 7 days"
    )
    recent_surgery_or_transfusion: bool = Field(
        ..., description="Major surgery or transfusion in the last 12 months"
    )
    recent_tattoo_or_piercing: bool = Field(
        ..., description="Tattoo / piercing in the last 6 months"
    )
    chronic_bloodborne_infection: bool = Field(
        ..., description="HIV or hepatitis B/C (permanent deferral)"
    )

    # ── Female-only criteria (ignored for male donors) ─────────────────────────
    pregnant: bool = Field(False, description="Currently pregnant (female only)")
    breastfeeding: bool = Field(False, description="Currently breastfeeding (female only)")
    recent_childbirth: bool = Field(
        False, description="Gave birth in the last 6 months (female only)"
    )
    # Back-compat: older clients sent a single combined flag.
    pregnant_or_breastfeeding: bool = Field(False)


def _check_eligibility(payload: "DonorEnrollSchema") -> Optional[str]:
    """Return a human-readable rejection reason, or None if the donor qualifies."""
    if payload.weight_kg < 50:
        return "Minimum donor weight is 50 kg."
    if payload.donated_recently:
        return "You must wait at least 56 days between normal blood donations."
    if payload.recent_illness:
        return (
            "Fever, cold, or an active infection in the past 7 days disqualifies "
            "donation. Please recover fully and try again."
        )
    if payload.recent_surgery_or_transfusion:
        return (
            "Major surgery or a blood transfusion in the last 12 months requires "
            "medical clearance before you can donate."
        )
    if payload.recent_tattoo_or_piercing:
        return "A tattoo or piercing in the last 6 months requires a deferral."
    if payload.chronic_bloodborne_infection:
        return "Donors with HIV or hepatitis B/C are not eligible to donate blood."

    # ── Female-only deferrals (never applied to male donors) ──────────────────
    if (payload.gender or "").strip().lower() == "female":
        if payload.pregnant or payload.pregnant_or_breastfeeding:
            return "Pregnant donors are temporarily deferred."
        if payload.breastfeeding:
            return (
                "Breastfeeding donors are temporarily deferred until about "
                "6 months after weaning."
            )
        if payload.recent_childbirth:
            return (
                "Donors who gave birth in the last 6 months are temporarily "
                "deferred."
            )
    return None


class DonorLocationUpdateSchema(BaseModel):
    """Live GPS ping — matching uses donor_profiles.gps_* (not phone cache)."""
    gps_latitude: float
    gps_longitude: float


# ── GET /api/donor/profile ────────────────────────────────────────────────────

@router.get("/profile")
def get_donor_profile(
    db: Session = Depends(get_db),
    current_user: dict = Depends(get_current_user),
):
    """Return the logged-in user's account info and donor profile (if enrolled)."""
    user = db.query(User).filter(User.user_id == current_user["user_id"]).first()
    if not user:
        raise HTTPException(status_code=404, detail="User not found.")

    donor = (
        db.query(DonorProfile)
        .filter(DonorProfile.user_id == current_user["user_id"])
        .first()
    )
    if donor:
        from controllers.matching_engine import refresh_donor_state

        # Catches donors who aged out, or whose admin lock lapsed.
        if refresh_donor_state(db, donor):
            db.commit()
            db.refresh(donor)

    from controllers.matching_engine import (
        cooldown_block_reason,
        lock_block_reason,
        screening_is_current,
    )

    return {
        "user_id": user.user_id,
        "full_name": user.full_name,
        "email": user.email,
        "phone_number": user.phone_number,
        "blood_group": user.blood_group,
        "gender": user.gender,
        "role": user.role,
        "donor_profile": (
            {
                "blood_group": donor.blood_group,
                "weight_kg": float(donor.weight_kg),
                "availability_status": donor.availability_status,
                "is_locked": bool(donor.is_locked),
                "dob": donor.dob.isoformat() if donor.dob else None,
                "dob_verified": bool(donor.dob_verified),
                "block_reason": lock_block_reason(donor),
                # The questionnaire is not due while the donor is still resting.
                "needs_screening": not screening_is_current(donor)
                and not cooldown_block_reason(donor),
                "last_donation_date": (
                    donor.last_donation_date.isoformat()
                    if donor.last_donation_date
                    else None
                ),
                "trust": trust_for_donor(db, donor.donor_id),
            }
            if donor
            else None
        ),
    }


# ── POST /api/donor/enroll ────────────────────────────────────────────────────

@router.post("/enroll", status_code=status.HTTP_201_CREATED)
def enroll_as_donor(
    payload: DonorEnrollSchema,
    db: Session = Depends(get_db),
    current_user: dict = Depends(get_current_user),
):
    """
    Dual-Role Enrolment: any authenticated user (regardless of their login
    role — Recipient or Admin) can register a DonorProfile here to volunteer
    as a blood donor.  If a DonorProfile already exists this is a no-op.
    """
    from controllers.matching_engine import (
        DONOR_AGE_LIMIT,
        age_block_reason,
        cooldown_block_reason,
        donor_age_years,
        lock_block_reason,
        refresh_donor_state,
        sync_age_lock,
        withdraw_donor_matches,
    )

    # Age always comes from the date of birth, never from a client-sent number.
    try:
        dob_parsed = datetime.strptime(payload.dob, "%Y-%m-%d").date()
    except ValueError:
        raise HTTPException(status_code=422, detail="Enter date of birth as YYYY-MM-DD.")
    if dob_parsed > datetime.utcnow().date():
        raise HTTPException(status_code=422, detail="Date of birth cannot be in the future.")

    existing = (
        db.query(DonorProfile)
        .filter(DonorProfile.user_id == current_user["user_id"])
        .first()
    )
    if existing:
        # If either the stored or the newly declared birth date is over the
        # limit, the older age wins. An ID-verified date is never replaced.
        if (
            not existing.dob_verified
            and donor_age_years(dob_parsed) >= DONOR_AGE_LIMIT
            and donor_age_years(existing.dob) < DONOR_AGE_LIMIT
        ):
            existing.dob = dob_parsed
        if refresh_donor_state(db, existing):
            db.commit()
        declared = None if existing.dob_verified else age_block_reason(dob_parsed)
        blocked = lock_block_reason(existing) or declared
        if blocked:
            raise HTTPException(status_code=422, detail=blocked)

        resting = cooldown_block_reason(existing)
        if resting:
            raise HTTPException(status_code=409, detail=resting)

        # A profile created at signup still has to pass the questionnaire.
        rejection = _check_eligibility(payload)
        if rejection:
            existing.screened_on = None
            existing.availability_status = "Inactive"
            withdraw_donor_matches(db, existing.user_id, include_accepted=True)
            db.commit()
            raise HTTPException(status_code=422, detail=rejection)

        existing.weight_kg = payload.weight_kg
        existing.screened_on = datetime.utcnow().date()
        existing.availability_status = "Active"
        db.commit()
        return {
            "message": "Eligibility confirmed. You are available to donate.",
            "blood_group": existing.blood_group,
            "availability_status": existing.availability_status,
        }

    # Mandatory medical-eligibility gate — block ineligible self-enrolment.
    rejection = age_block_reason(dob_parsed) or _check_eligibility(payload)
    if rejection:
        if donor_age_years(dob_parsed) >= DONOR_AGE_LIMIT:
            # Reaching the limit is permanent (unlike every other deferral, and
            # unlike being under age), so persist a Locked profile.
            profile = DonorProfile(
                user_id=current_user["user_id"],
                gps_latitude=payload.gps_latitude,
                gps_longitude=payload.gps_longitude,
                weight_kg=payload.weight_kg,
                dob=dob_parsed,
                haemoglobin_level=13.5,
            )
            sync_age_lock(db, profile)
            db.add(profile)
            db.commit()
        raise HTTPException(status_code=422, detail=rejection)

    from controllers.matching_engine import parse_coords

    if parse_coords(payload.gps_latitude, payload.gps_longitude, current_user["user_id"], "donor") is None:
        raise HTTPException(
            status_code=400,
            detail="Invalid donor GPS. Enable location permission and retry enrolment.",
        )

    # Blood group lives on users (single source of truth); sync it from enrolment input.
    owner = db.query(User).filter(User.user_id == current_user["user_id"]).first()
    if owner and payload.blood_group:
        owner.blood_group = payload.blood_group
    if owner and (payload.gender or "").strip().capitalize() in {"Male", "Female"}:
        owner.gender = payload.gender.strip().capitalize()

    profile = DonorProfile(
        user_id=current_user["user_id"],
        gps_latitude=payload.gps_latitude,
        gps_longitude=payload.gps_longitude,
        weight_kg=payload.weight_kg,
        dob=dob_parsed,
        haemoglobin_level=13.5,
        availability_status="Active",
        is_locked=False,
        screened_on=datetime.utcnow().date(),
    )
    db.add(profile)
    db.commit()
    db.refresh(profile)

    return {
        "message": "Successfully enrolled as a donor volunteer.",
        "blood_group": profile.blood_group,
        "availability_status": profile.availability_status,
    }


# ── PUT /api/donor/location ───────────────────────────────────────────────────

@router.put("/location")
def update_donor_location(
    payload: DonorLocationUpdateSchema,
    db: Session = Depends(get_db),
    current_user: dict = Depends(get_current_user),
):
    """
    Refresh donor GPS on the profile used by the matching engine.
    Call this whenever the donor opens Active Alerts or toggles availability.
    """
    from controllers.matching_engine import _dbg

    donor = (
        db.query(DonorProfile)
        .filter(DonorProfile.user_id == current_user["user_id"])
        .first()
    )
    if not donor:
        raise HTTPException(
            status_code=404,
            detail="No donor profile found. Enroll first via POST /api/donor/enroll.",
        )

    old_lat = float(donor.gps_latitude)
    old_lon = float(donor.gps_longitude)
    donor.gps_latitude = payload.gps_latitude
    donor.gps_longitude = payload.gps_longitude
    db.commit()

    _dbg(
        f"PUT /api/donor/location user_id={current_user['user_id']} "
        f"({old_lat:.5f},{old_lon:.5f}) → "
        f"({payload.gps_latitude:.5f},{payload.gps_longitude:.5f})"
    )

    return {
        "message": "Donor location updated.",
        "gps_latitude": float(donor.gps_latitude),
        "gps_longitude": float(donor.gps_longitude),
    }


# ── PUT /api/donor/availability ───────────────────────────────────────────────

@router.get("/cooldown")
def get_donor_cooldown(
    db: Session = Depends(get_db),
    current_user: dict = Depends(get_current_user),
):
    """
    Returns the 56-day donation deferral status for the current user.
    Frontend uses this to display the cooldown screen instead of the donor feed.
    """
    from controllers.matching_engine import get_donor_cooldown

    donor = (
        db.query(DonorProfile)
        .filter(DonorProfile.user_id == current_user["user_id"])
        .first()
    )
    if not donor:
        return {"is_in_cooldown": False, "days_remaining": 0, "has_donor_profile": False}

    cooldown = get_donor_cooldown(donor)
    cooldown["has_donor_profile"] = True
    return cooldown


@router.put("/availability")
def update_availability(
    payload: AvailabilityUpdateSchema,
    db: Session = Depends(get_db),
    current_user: dict = Depends(get_current_user),  # Any role — not just Donor
):
    """
    Toggle donor availability.  Open to ANY authenticated user who has a
    DonorProfile (i.e. enrolled via /api/donor/enroll or during Donor registration).
    """
    allowed = {"Active", "Inactive"}
    if payload.status not in allowed:
        raise HTTPException(
            status_code=400,
            detail=f"Status must be one of {allowed}.",
        )

    donor = (
        db.query(DonorProfile)
        .filter(DonorProfile.user_id == current_user["user_id"])
        .first()
    )
    if not donor:
        raise HTTPException(
            status_code=404,
            detail="No donor profile found. Enroll first via POST /api/donor/enroll.",
        )

    from controllers.matching_engine import (
        donation_block_reason,
        lock_block_reason,
        refresh_donor_state,
    )

    if refresh_donor_state(db, donor):
        db.commit()
    if payload.status == "Active":
        reason = donation_block_reason(donor)
        if reason:
            raise HTTPException(status_code=422, detail=reason)
    elif lock_block_reason(donor) and donor.availability_status == "Locked":
        return {"availability_status": donor.availability_status}

    donor.availability_status = payload.status
    db.commit()
    return {"availability_status": donor.availability_status}


# ── GET /api/donor/history ────────────────────────────────────────────────────

@router.get("/history")
def donor_history(
    db: Session = Depends(get_db),
    current_user: dict = Depends(get_current_user),
):
    """Completed donations made by the caller, newest first."""
    donor = (
        db.query(DonorProfile)
        .filter(DonorProfile.user_id == current_user["user_id"])
        .first()
    )
    if not donor:
        return {"total_donations": 0, "donations": [], "trust": trust_from_count(0)}

    rows = (
        db.query(DonorDonationHistory, BloodRequest)
        .outerjoin(BloodRequest, DonorDonationHistory.request_id == BloodRequest.request_id)
        .filter(DonorDonationHistory.donor_id == donor.donor_id)
        .order_by(DonorDonationHistory.donated_on.desc(), DonorDonationHistory.donation_id.desc())
        .all()
    )
    return {
        "total_donations": sum(h.units for h, _ in rows),
        "trust": trust_for_donor(db, donor.donor_id),
        "donations": [
            {
                "donation_id": h.donation_id,
                "request_id": h.request_id,
                "donated_on": h.donated_on.isoformat(),
                "units": h.units,
                "blood_group": r.blood_group_needed if r else None,
                "exchange": bool(r) and is_exchange(db, current_user["user_id"], r),
                "counts_towards_trust": h.verified_via in COUNTED_METHODS,
                "trust_score_after": h.trust_score_after,
            }
            for h, r in rows
        ],
    }

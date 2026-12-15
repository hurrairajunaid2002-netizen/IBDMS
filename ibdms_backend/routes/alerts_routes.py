import secrets
from datetime import datetime, timedelta

from fastapi import APIRouter, BackgroundTasks, Depends, HTTPException, status
from sqlalchemy import or_
from sqlalchemy.orm import Session

from config.database import get_db
from middleware.auth_guard import get_current_user
from models.donor import DonorProfile
from models.match import DonorMatchResponse
from models.request import BloodRequest
from models.user import User
from schemas.match_schema import (
    AlertFeedDTO,
    AlertFeedItemDTO,
    MatchActionResponseDTO,
    VerifyDonationSchema,
)
from controllers.blood_compatibility import is_donor_compatible
from controllers.matching_engine import (
    cooldown_block_reason,
    donation_block_reason,
    lock_block_reason,
    calculate_haversine_distance,
    get_donor_cooldown,
    refresh_donor_state,
)
from controllers.matching_service import (
    DONOR_RESPONSE_SECONDS,
    assert_request_owner,
    distance_label,
    count_accepted_matches,
    count_exchange_pledges,
    count_secured_matches,
    is_exchange,
    donor_alias,
    expire_stale_matches,
    get_request_or_404,
    respond_seconds_left,
    to_authorized_donor,
    to_match_overview,
)
from controllers.notification_tasks import (
    schedule_donation_code_email,
    schedule_donation_completed_emails,
    schedule_match_accepted_emails,
    schedule_recipient_accepted_email,
)

from controllers.history_service import record_completed_donation
from controllers.trust_service import (
    VERIFIED_BY_RECIPIENT,
    trust_for_donor,
    trust_for_user_ids,
    trust_from_count,
)
from controllers.ws_hub import hub

router = APIRouter(prefix="/api/alerts", tags=["Alerts & Consent Pipeline"])

_WAITING_STATES = ("FOUND", "CONTINUED_SEARCH")
_DECISION_STATES = ("FOUND",)


def _iso(dt) -> str | None:
    return dt.isoformat() if dt else None


@router.get("/feed", response_model=AlertFeedDTO)
def get_alert_feed(
    seen_alert_ids: str = "",
    db: Session = Depends(get_db),
    current_user: dict = Depends(get_current_user),
):
    """Polling inbox — JWT-scoped. Poll every 4 s from Flutter while screen is active."""
    user_id = current_user["user_id"]
    seen = {x.strip() for x in (seen_alert_ids or "").split(",") if x.strip()}
    alerts: list[AlertFeedItemDTO] = []
    now = datetime.utcnow()
    if expire_stale_matches(db):
        db.commit()

    donor_matches = (
        db.query(DonorMatchResponse, BloodRequest)
        .join(BloodRequest, DonorMatchResponse.request_id == BloodRequest.request_id)
        .filter(
            DonorMatchResponse.donor_user_id == user_id,
            BloodRequest.recipient_user_id != user_id,
            or_(
                DonorMatchResponse.status == "ACCEPTED",
                (DonorMatchResponse.status == "FOUND")
                & (DonorMatchResponse.expires_at > now),
            ),
            BloodRequest.status.in_(("Pending", "Fulfilled")),
        )
        .order_by(DonorMatchResponse.created_at.desc())
        .limit(50)
        .all()
    )

    donor = db.query(DonorProfile).filter(DonorProfile.user_id == user_id).first()
    for match, req in donor_matches:
        can_donate = bool(donor) and is_donor_compatible(
            donor.blood_group, req.blood_group_needed
        )
        if match.status == "FOUND":
            title = f"Urgent! {req.blood_group_needed} patient nearby"
            msg = (
                f"A patient {distance_label(float(match.distance_km))} "
                f"needs {req.blood_group_needed} blood. "
            ) + (
                "Can you donate? Accept or decline."
                if can_donate
                else "Your group differs, but you can help as a replacement donor "
                "at the blood bank. Accept or decline."
            )
        else:
            title = f"You accepted — {req.blood_group_needed} request"
            msg = "Open the app for the recipient's contact details."

        alerts.append(
            AlertFeedItemDTO(
                alert_id=f"match-{match.match_id}",
                alert_type="donor_match",
                title=title,
                message=msg,
                match_id=match.match_id,
                request_id=req.request_id,
                status=match.status,
                blood_group=req.blood_group_needed,
                can_donate=can_donate,
                distance_km=float(match.distance_km),
                respond_seconds_left=respond_seconds_left(match),
                created_at=_iso(match.created_at),
            )
        )

    recipient_requests = (
        db.query(BloodRequest)
        .filter(
            BloodRequest.recipient_user_id == user_id,
            BloodRequest.status.in_(("Pending", "Fulfilled")),
        )
        .order_by(BloodRequest.created_at.desc())
        .limit(10)
        .all()
    )

    for req in recipient_requests:
        found_matches = (
            db.query(DonorMatchResponse)
            .filter(
                DonorMatchResponse.request_id == req.request_id,
                DonorMatchResponse.status.in_(_DECISION_STATES),
            )
            .count()
        )
        backup_count = (
            db.query(DonorMatchResponse)
            .filter(
                DonorMatchResponse.request_id == req.request_id,
                DonorMatchResponse.status == "CONTINUED_SEARCH",
            )
            .count()
        )
        accepted_count = count_accepted_matches(db, req.request_id)

        completed_matches = (
            db.query(DonorMatchResponse)
            .filter(
                DonorMatchResponse.request_id == req.request_id,
                DonorMatchResponse.status == "COMPLETED",
                DonorMatchResponse.updated_at >= now - timedelta(hours=24),
            )
            .order_by(DonorMatchResponse.updated_at.desc())
            .limit(5)
            .all()
        )
        for cm in completed_matches:
            alerts.append(
                AlertFeedItemDTO(
                    alert_id=f"donation-completed-{cm.match_id}",
                    alert_type="donation_completed",
                    title="Donation completed!",
                    message=_COMPLETED_MESSAGE,
                    match_id=cm.match_id,
                    request_id=req.request_id,
                    status=cm.status,
                    blood_group=req.blood_group_needed,
                    created_at=_iso(cm.updated_at),
                )
            )

        withdrawn = (
            db.query(DonorMatchResponse)
            .filter(
                DonorMatchResponse.request_id == req.request_id,
                DonorMatchResponse.status == "EXPIRED",
                DonorMatchResponse.donation_code.isnot(None),
            )
            .all()
        )
        for wm in withdrawn:
            alerts.append(
                AlertFeedItemDTO(
                    alert_id=f"donor-withdrawn-{wm.match_id}",
                    alert_type="donor_withdrawn",
                    title="A donor can no longer donate",
                    message=(
                        "A donor who accepted your request is no longer able to "
                        "donate. Please do not wait for them."
                    ),
                    match_id=wm.match_id,
                    request_id=req.request_id,
                    status=wm.status,
                    blood_group=req.blood_group_needed,
                    created_at=_iso(wm.updated_at),
                )
            )

        # "Donor found" is reserved for a real acceptance. Alerts sent to donors
        # (found_matches) are NOT a found donor, so they raise no recipient alert.
        if accepted_count:
            msg = f"{accepted_count} donor(s) accepted your request."
            alerts.append(
                AlertFeedItemDTO(
                    alert_id=f"request-{req.request_id}",
                    alert_type="recipient_match_found",
                    title=f"Donor found — {req.blood_group_needed}",
                    message=msg,
                    request_id=req.request_id,
                    status=req.status,
                    blood_group=req.blood_group_needed,
                    created_at=_iso(req.created_at),
                    payload={
                        "found_count": found_matches,
                        "backup_count": backup_count,
                        "accepted_count": accepted_count,
                        "current_radius_km": float(req.current_radius_km or 5),
                    },
                )
            )

    trigger_types = ("donor_match", "recipient_match_found", "donation_completed", "donor_withdrawn")
    new_alerts = [
        a
        for a in alerts
        if a.alert_id not in seen
        and a.alert_type in trigger_types
        and (
            (a.alert_type == "donor_match" and a.status in ("FOUND", "ACCEPTED"))
            or (
                a.alert_type == "recipient_match_found"
                and (a.payload or {}).get("accepted_count", 0) > 0
            )
            or a.alert_type in ("donation_completed", "donor_withdrawn")
        )
    ]

    return AlertFeedDTO(
        count=len(alerts),
        alerts=alerts,
        new_alerts=new_alerts,
        polled_at=datetime.utcnow().isoformat() + "Z",
    )


def _recipient_contact(db: Session, req: BloodRequest, donor_user_id: int) -> dict:
    """Recipient details handed to the donor once the donor has accepted."""
    recipient = db.query(User).filter(User.user_id == req.recipient_user_id).first()

    # Prefer the recipient's live location (pushed while the request is active)
    # so the donor navigates to where they actually are; fall back to the fixed
    # posting point if there's no recent live fix (stale after 15 minutes).
    lat = float(req.request_latitude)
    lon = float(req.request_longitude)
    location_is_live = False
    if (
        req.recipient_live_lat is not None
        and req.recipient_live_lon is not None
        and req.recipient_loc_updated_at is not None
        and (datetime.utcnow() - req.recipient_loc_updated_at) <= timedelta(minutes=15)
    ):
        lat = float(req.recipient_live_lat)
        lon = float(req.recipient_live_lon)
        location_is_live = True

    return {
        "full_name": recipient.full_name if recipient else None,
        "phone": (recipient.phone_number or None) if recipient else None,
        "email": (recipient.email or None) if recipient else None,
        "request_id": req.request_id,
        "blood_group": req.blood_group_needed,
        "exchange": bool(donor_user_id) and is_exchange(db, donor_user_id, req),
        "units_required": req.units_required,
        "request_latitude": lat,
        "request_longitude": lon,
        "location_is_live": location_is_live,
        "meeting_bank_name": req.meeting_bank_name,
        "meeting_bank_lat": (
            float(req.meeting_bank_lat) if req.meeting_bank_lat is not None else None
        ),
        "meeting_bank_lon": (
            float(req.meeting_bank_lon) if req.meeting_bank_lon is not None else None
        ),
    }


def _assert_donor_allowed(
    db: Session, user_id: int, require_screening: bool = True
) -> None:
    """Refuse a donation step from a donor who is locked, over-age or unscreened."""
    donor = db.query(DonorProfile).filter(DonorProfile.user_id == user_id).first()
    if not donor:
        raise HTTPException(
            status_code=400,
            detail="Enrol as a donor volunteer before responding to requests.",
        )
    if refresh_donor_state(db, donor):
        db.commit()
    locked = lock_block_reason(donor)
    if locked:
        raise HTTPException(status_code=403, detail=locked)
    resting = cooldown_block_reason(donor)
    if resting:
        raise HTTPException(status_code=409, detail=resting)
    if require_screening:
        reason = donation_block_reason(donor)
        if reason:
            raise HTTPException(status_code=403, detail=reason)


def _close_if_enough(db: Session, req: BloodRequest) -> None:
    """A confirmed replacement donation can complete a request."""
    db.flush()
    if req.status == "Pending" and (
        count_secured_matches(db, req.request_id) >= req.units_required
    ):
        req.status = "Fulfilled"
        req.closed_at = datetime.utcnow()
        db.flush()
        expire_stale_matches(db)


_COMPLETED_MESSAGE = (
    "A donor has confirmed their donation for your request. "
    "Thank you for using IBDMS."
)


def _push_donation_completed(match: DonorMatchResponse, req: BloodRequest) -> None:
    """Tell the recipient's open app the moment the donation is recorded."""
    hub.enqueue(
        req.recipient_user_id,
        {
            "type": "donation_completed",
            "match_id": match.match_id,
            "request_id": req.request_id,
            "message": _COMPLETED_MESSAGE,
        },
    )


def _push_trust_updated(db: Session, match: DonorMatchResponse) -> dict:
    """
    Tell the donor's open app their Trust Factor changed, the moment a donation
    is recorded, so every screen updates without a refresh. Returns the payload
    so the HTTP response can carry the same figures.
    """
    donor = (
        db.query(DonorProfile)
        .filter(DonorProfile.user_id == match.donor_user_id)
        .first()
    )
    trust = trust_for_donor(db, donor.donor_id) if donor else trust_from_count(0)
    hub.enqueue(match.donor_user_id, {"type": "trust_updated", "trust": trust})
    return trust


def _new_donation_code() -> str:
    """A 6-digit, cryptographically-random hand-off code."""
    return f"{secrets.randbelow(1_000_000):06d}"


def _finalize_accept(
    db: Session,
    background_tasks: BackgroundTasks,
    match: DonorMatchResponse,
    req: BloodRequest,
) -> MatchActionResponseDTO:
    """
    Transition a FOUND invitation to ACCEPTED, fulfil the request when enough
    donors have accepted, notify both parties, and return the donor-facing
    response with the recipient's contact. Shared by the invitation-accept and
    the proactive-volunteer endpoints.

    Preconditions (enforced by callers): `req` is row-locked and Pending, and
    `match` is the current user's FOUND invitation for that request.
    """
    now = datetime.utcnow()
    exchange = is_exchange(db, match.donor_user_id, req)
    secured_before = count_secured_matches(db, req.request_id)
    if secured_before >= req.units_required:
        raise HTTPException(
            status_code=409, detail="Enough donors have already accepted this request."
        )
    # Limits how many people receive the patient's contact details.
    if exchange and count_exchange_pledges(db, req.request_id) >= req.units_required:
        raise HTTPException(
            status_code=409,
            detail="Enough replacement donors have already offered to help.",
        )

    match.status = "ACCEPTED"
    match.expires_at = None
    match.updated_at = now
    # Generate the hand-off code once, on first acceptance. Kept stable if the
    # donor somehow re-accepts so the recipient's copy never goes stale.
    if not match.donation_code:
        match.donation_code = _new_donation_code()
    closed_for = []
    if not exchange and secured_before + 1 >= req.units_required:
        req.status = "Fulfilled"
        req.closed_at = now
        # Donors still holding an open invitation lose it; tell them instantly.
        closed_for = [
            m.donor_user_id
            for m in db.query(DonorMatchResponse).filter(
                DonorMatchResponse.request_id == req.request_id,
                DonorMatchResponse.status == "FOUND",
                DonorMatchResponse.match_id != match.match_id,
            )
        ]
        db.flush()
        expire_stale_matches(db)  # remaining invitations on this request lapse
    db.commit()
    db.refresh(match)

    # Real-time sync: the recipient flips to "Donor found" only now, and any
    # other donors still deciding see the request close.
    hub.enqueue(
        req.recipient_user_id,
        {
            "type": "match_accepted",
            "status": "ACCEPTED",
            "request_id": req.request_id,
            "match_id": match.match_id,
        },
    )
    for uid in closed_for:
        hub.enqueue(
            uid,
            {
                "type": "request_closed",
                "status": "EXPIRED",
                "request_id": req.request_id,
            },
        )

    donor = db.query(User).filter(User.user_id == match.donor_user_id).first()
    recipient = db.query(User).filter(User.user_id == req.recipient_user_id).first()

    if donor and recipient:
        schedule_match_accepted_emails(
            background_tasks,
            donor.email or "",
            donor.full_name,
            recipient.full_name,
            recipient.phone_number or "",
            req.blood_group_needed,
            float(req.request_latitude),
            float(req.request_longitude),
            req.request_id,
        )
        schedule_recipient_accepted_email(
            background_tasks,
            recipient.email or "",
            recipient.full_name,
            donor.full_name,
            donor.phone_number or "",
            req.blood_group_needed,
            float(req.request_latitude),
            float(req.request_longitude),
            req.request_id,
        )
        # Send the recipient the hand-off code to read to the donor.
        schedule_donation_code_email(
            background_tasks,
            recipient.email or "",
            recipient.full_name,
            donor.full_name,
            req.blood_group_needed,
            match.donation_code or "",
        )
        if recipient.fcm_token:
            from controllers.notification_controller import send_fcm_push

            background_tasks.add_task(
                send_fcm_push,
                recipient.fcm_token,
                "A donor accepted your request",
                f"{donor.full_name.split()[0]} agreed to "
                + ("help as a replacement donor" if exchange else "donate")
                + f" for your {req.blood_group_needed} request. Your confirmation code is "
                f"{match.donation_code} — give it to the donor at the meeting point.",
                {
                    "type": "match_accepted",
                    "match_id": str(match.match_id),
                    "request_id": str(req.request_id),
                    "donation_code": match.donation_code or "",
                },
            )

    return MatchActionResponseDTO(
        match_id=match.match_id,
        status=match.status,
        message="Thank you! The recipient has been notified. Their contact details are below.",
        recipient_contact=_recipient_contact(db, req, match.donor_user_id),
    )


@router.post("/matches/{match_id}/connect", response_model=MatchActionResponseDTO)
def connect_with_donor(
    match_id: int,
    db: Session = Depends(get_db),
    current_user: dict = Depends(get_current_user),
):
    """
    Recipient asks for a donor's contact details.
    Only works once the DONOR has accepted; the recipient cannot force a connection.
    """
    match = db.query(DonorMatchResponse).filter(
        DonorMatchResponse.match_id == match_id
    ).first()
    if not match:
        raise HTTPException(status_code=404, detail="Match not found.")

    req = get_request_or_404(db, match.request_id)
    assert_request_owner(req, current_user["user_id"])

    if match.status not in ("ACCEPTED", "COMPLETED"):
        raise HTTPException(
            status_code=409,
            detail="The donor has not accepted yet. Contact details unlock when they do.",
        )

    donor = db.query(User).filter(User.user_id == match.donor_user_id).first()
    return MatchActionResponseDTO(
        match_id=match.match_id,
        status=match.status,
        message="Donor accepted. Contact details are available.",
        overview=to_match_overview(
            match,
            req,
            donor.full_name if donor else "Donor",
            trust_for_user_ids(db, [match.donor_user_id]).get(match.donor_user_id),
        ),
        authorized=to_authorized_donor(db, match, req),
    )


@router.post("/matches/{match_id}/accept", response_model=MatchActionResponseDTO)
def donor_accept_match(
    match_id: int,
    background_tasks: BackgroundTasks,
    db: Session = Depends(get_db),
    current_user: dict = Depends(get_current_user),
):
    """
    Donor agrees to help. FOUND -> ACCEPTED: this is the ONLY way contact details
    are shared. The recipient is notified and receives the donor's contact;
    the donor receives the recipient's contact and the pickup location.
    """
    match = db.query(DonorMatchResponse).filter(
        DonorMatchResponse.match_id == match_id
    ).first()
    if not match:
        raise HTTPException(status_code=404, detail="Match not found.")
    if match.donor_user_id != current_user["user_id"]:
        raise HTTPException(status_code=403, detail="Not your match invitation.")

    if match.status == "FOUND":
        _assert_donor_allowed(db, current_user["user_id"])

    # Lock the request row so two donors cannot both take the last unit.
    req = (
        db.query(BloodRequest)
        .filter(BloodRequest.request_id == match.request_id)
        .with_for_update()
        .first()
    )
    if not req:
        raise HTTPException(status_code=404, detail="Request not found.")
    if req.recipient_user_id == current_user["user_id"]:
        raise HTTPException(status_code=400, detail="Cannot accept your own request.")

    if match.status == "ACCEPTED":
        return MatchActionResponseDTO(
            match_id=match.match_id,
            status=match.status,
            message="You already accepted this request.",
            recipient_contact=_recipient_contact(db, req, match.donor_user_id),
        )
    if match.status == "EXPIRED" and match.expires_at is not None:
        raise HTTPException(status_code=410, detail="This invitation has expired.")
    if match.status != "FOUND":
        raise HTTPException(status_code=400, detail=f"This invitation is {match.status}.")

    now = datetime.utcnow()
    if match.expires_at is not None and match.expires_at <= now:
        match.status = "EXPIRED"
        db.commit()
        raise HTTPException(status_code=410, detail="This invitation has expired.")
    if req.status != "Pending":
        match.status = "EXPIRED"
        match.expires_at = None
        db.commit()
        raise HTTPException(status_code=409, detail="This request is no longer open.")
    return _finalize_accept(db, background_tasks, match, req)


@router.post("/requests/{request_id}/volunteer", response_model=MatchActionResponseDTO)
def volunteer_for_request(
    request_id: int,
    background_tasks: BackgroundTasks,
    db: Session = Depends(get_db),
    current_user: dict = Depends(get_current_user),
):
    """
    Donor proactively offers to donate for a request they can see in their feed
    (rather than waiting to be invited by the matching engine). Creates — or
    revives — the donor's invitation and immediately accepts it, applying the
    same eligibility gates the matcher uses: blood compatibility and the 56-day
    cooldown. Contact details are shared exactly as with a normal acceptance.
    """
    user_id = current_user["user_id"]

    donor = (
        db.query(DonorProfile).filter(DonorProfile.user_id == user_id).first()
    )
    if not donor:
        raise HTTPException(
            status_code=400,
            detail="Enrol as a donor volunteer before responding to requests.",
        )

    _assert_donor_allowed(db, user_id)

    cooldown = get_donor_cooldown(donor)
    if cooldown.get("is_in_cooldown"):
        raise HTTPException(
            status_code=409,
            detail=(
                f"You are in your {cooldown.get('days_remaining', 0)}-day rest "
                "period and cannot donate yet."
            ),
        )

    # Lock the request row so a volunteer and an invited donor cannot both take
    # the last unit at the same time.
    req = (
        db.query(BloodRequest)
        .filter(BloodRequest.request_id == request_id)
        .with_for_update()
        .first()
    )
    if not req:
        raise HTTPException(status_code=404, detail="Request not found.")
    if req.recipient_user_id == user_id:
        raise HTTPException(
            status_code=400, detail="You cannot volunteer for your own request."
        )
    if req.status != "Pending":
        raise HTTPException(status_code=409, detail="This request is no longer open.")

    distance = 0.0
    if donor.gps_latitude is not None and donor.gps_longitude is not None:
        distance = round(
            calculate_haversine_distance(
                float(req.request_latitude),
                float(req.request_longitude),
                float(donor.gps_latitude),
                float(donor.gps_longitude),
            ),
            2,
        )

    match = (
        db.query(DonorMatchResponse)
        .filter(
            DonorMatchResponse.request_id == req.request_id,
            DonorMatchResponse.donor_user_id == user_id,
        )
        .first()
    )
    if match and match.status in ("ACCEPTED", "COMPLETED"):
        return MatchActionResponseDTO(
            match_id=match.match_id,
            status=match.status,
            message="You already accepted this request.",
            recipient_contact=_recipient_contact(db, req, match.donor_user_id),
        )

    # An invitation that ran out of time cannot be taken up by volunteering.
    if match and match.expires_at is not None and (
        match.status == "EXPIRED"
        or (match.status == "FOUND" and match.expires_at <= datetime.utcnow())
    ):
        match.status = "EXPIRED"
        db.commit()
        raise HTTPException(status_code=410, detail="This invitation has expired.")

    deadline = datetime.utcnow() + timedelta(seconds=DONOR_RESPONSE_SECONDS)
    if match is None:
        match = DonorMatchResponse(
            request_id=req.request_id,
            donor_user_id=user_id,
            status="FOUND",
            distance_km=distance,
            expires_at=deadline,
        )
        db.add(match)
    else:
        # Revive a previously declined / expired invitation.
        match.status = "FOUND"
        match.distance_km = distance
        match.expires_at = deadline
        match.updated_at = datetime.utcnow()
    db.flush()

    return _finalize_accept(db, background_tasks, match, req)


@router.post("/matches/{match_id}/reject", response_model=MatchActionResponseDTO)
def reject_match(
    match_id: int,
    db: Session = Depends(get_db),
    current_user: dict = Depends(get_current_user),
):
    """Donor declines an invitation (FOUND -> REJECTED). The donor is not asked again."""
    match = db.query(DonorMatchResponse).filter(
        DonorMatchResponse.match_id == match_id
    ).first()
    if not match:
        raise HTTPException(status_code=404, detail="Match not found.")
    if match.donor_user_id != current_user["user_id"]:
        raise HTTPException(status_code=403, detail="Not your match invitation.")
    if match.status != "FOUND":
        raise HTTPException(
            status_code=400, detail=f"Cannot decline a match that is {match.status}."
        )

    match.status = "REJECTED"
    match.expires_at = None
    match.updated_at = datetime.utcnow()
    db.commit()
    return MatchActionResponseDTO(
        match_id=match.match_id,
        status=match.status,
        message="Request declined.",
    )


@router.post("/matches/{match_id}/complete", response_model=MatchActionResponseDTO)
def complete_match(
    background_tasks: BackgroundTasks,
    match_id: int,
    db: Session = Depends(get_db),
    current_user: dict = Depends(get_current_user),
):
    match = db.query(DonorMatchResponse).filter(
        DonorMatchResponse.match_id == match_id
    ).with_for_update().first()
    if not match:
        raise HTTPException(status_code=404, detail="Match not found.")

    req = get_request_or_404(db, match.request_id)
    user_id = current_user["user_id"]
    if user_id not in (match.donor_user_id, req.recipient_user_id):
        raise HTTPException(status_code=403, detail="Not authorized for this match.")

    # The donor must prove the hand-off with the code (verify-donation).
    if user_id != req.recipient_user_id:
        raise HTTPException(
            status_code=403,
            detail="Donors confirm a donation with the recipient's 6-digit code.",
        )
    if match.status == "ACCEPTED":
        _assert_donor_allowed(db, match.donor_user_id, require_screening=False)
    if match.status != "ACCEPTED":
        raise HTTPException(status_code=400, detail="Only ACCEPTED matches can be completed.")

    match.status = "COMPLETED"
    match.updated_at = datetime.utcnow()
    match.donation_code = None  # code consumed once the donation is recorded
    # Confirmed by the recipient without the donor's code: kept in the history
    # but it does not count towards the donor's Trust Factor.
    record_completed_donation(db, match, req, verified_via=VERIFIED_BY_RECIPIENT)
    _close_if_enough(db, req)
    db.commit()
    _push_donation_completed(match, req)
    trust = _push_trust_updated(db, match)
    schedule_donation_completed_emails(background_tasks, db, match, req)

    authorized = to_authorized_donor(db, match, req)
    return MatchActionResponseDTO(
        match_id=match.match_id,
        status=match.status,
        message="Match marked complete.",
        authorized=authorized,
        trust=trust,
    )


@router.post("/matches/{match_id}/verify-donation", response_model=MatchActionResponseDTO)
def verify_donation(
    background_tasks: BackgroundTasks,
    match_id: int,
    payload: VerifyDonationSchema,
    db: Session = Depends(get_db),
    current_user: dict = Depends(get_current_user),
):
    """
    Donor confirms the donation by entering the code the recipient gave them at
    the meeting point. Only the donor on the match may do this, and only while
    the match is ACCEPTED. On success the donation is recorded (which starts the
    donor's 56-day cooldown) and the code is consumed.
    """
    match = db.query(DonorMatchResponse).filter(
        DonorMatchResponse.match_id == match_id
    ).with_for_update().first()
    if not match:
        raise HTTPException(status_code=404, detail="Match not found.")
    if match.donor_user_id != current_user["user_id"]:
        raise HTTPException(
            status_code=403, detail="Only the donor can confirm this donation."
        )

    req = get_request_or_404(db, match.request_id)

    if match.status == "COMPLETED":
        return MatchActionResponseDTO(
            match_id=match.match_id,
            status=match.status,
            message="This donation has already been confirmed.",
        )
    if match.status == "ACCEPTED":
        _assert_donor_allowed(db, current_user["user_id"], require_screening=False)
    if match.status != "ACCEPTED":
        raise HTTPException(
            status_code=400,
            detail="Accept the request before confirming the donation.",
        )
    if not match.donation_code:
        raise HTTPException(
            status_code=409, detail="No confirmation code is set for this match."
        )

    submitted = (payload.code or "").strip()
    # Constant-time compare so a wrong code can't be guessed by timing.
    if not secrets.compare_digest(submitted, match.donation_code):
        raise HTTPException(
            status_code=400,
            detail="Incorrect code. Ask the recipient for the 6-digit confirmation code.",
        )

    match.status = "COMPLETED"
    match.updated_at = datetime.utcnow()
    match.donation_code = None  # single-use
    record_completed_donation(db, match, req)
    _close_if_enough(db, req)
    db.commit()
    _push_donation_completed(match, req)
    trust = _push_trust_updated(db, match)
    schedule_donation_completed_emails(background_tasks, db, match, req)

    return MatchActionResponseDTO(
        match_id=match.match_id,
        status=match.status,
        message="Donation confirmed and recorded. Thank you for saving a life!",
        recipient_contact=_recipient_contact(db, req, match.donor_user_id),
        trust=trust,
    )


@router.get("/matches/{match_id}", response_model=MatchActionResponseDTO)
def get_match_detail(
    match_id: int,
    db: Session = Depends(get_db),
    current_user: dict = Depends(get_current_user),
):
    match = db.query(DonorMatchResponse).filter(
        DonorMatchResponse.match_id == match_id
    ).first()
    if not match:
        raise HTTPException(status_code=404, detail="Match not found.")

    req = get_request_or_404(db, match.request_id)
    user_id = current_user["user_id"]
    if user_id not in (match.donor_user_id, req.recipient_user_id):
        raise HTTPException(status_code=403, detail="Not authorized.")

    donor = db.query(User).filter(User.user_id == match.donor_user_id).first()
    overview = to_match_overview(
        match,
        req,
        donor.full_name if donor else "Donor",
        trust_for_user_ids(db, [match.donor_user_id]).get(match.donor_user_id),
    )

    if match.status in ("ACCEPTED", "COMPLETED"):
        if user_id == req.recipient_user_id:
            return MatchActionResponseDTO(
                match_id=match.match_id,
                status=match.status,
                message="Authorized match details.",
                overview=overview,
                authorized=to_authorized_donor(db, match, req),
            )
        return MatchActionResponseDTO(
            match_id=match.match_id,
            status=match.status,
            message="Authorized match details.",
            overview=overview,
            recipient_contact=_recipient_contact(db, req, match.donor_user_id),
        )

    return MatchActionResponseDTO(
        match_id=match.match_id,
        status=match.status,
        message="Discovery view — choose Connect or Keep Searching.",
        overview=overview,
        search_continues=match.status == "CONTINUED_SEARCH",
    )

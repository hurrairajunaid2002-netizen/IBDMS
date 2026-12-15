from datetime import date

from sqlalchemy.orm import Session

from controllers.certificate_service import schedule_certificate
from controllers.matching_engine import withdraw_donor_matches
from controllers.trust_service import (
    VERIFIED_BY_CODE,
    snapshot_score,
)
from models.donor import DonorProfile
from models.history import DonorDonationHistory, RecipientReceiptHistory
from models.match import DonorMatchResponse
from models.request import BloodRequest


def record_completed_donation(
    db: Session,
    match: DonorMatchResponse,
    req: BloodRequest,
    verified_via: str = VERIFIED_BY_CODE,
) -> None:
    """
    Write one row to each history table when a match is completed.
    Idempotent per match (match_id is unique in both tables); caller commits.

    `verified_via` records how the donation was confirmed; only code-verified
    donations raise the donor's Trust Factor (see trust_service).
    """
    today = date.today()

    donor = (
        db.query(DonorProfile)
        .filter(DonorProfile.user_id == match.donor_user_id)
        .first()
    )
    if donor and not db.query(DonorDonationHistory).filter_by(match_id=match.match_id).first():
        row = DonorDonationHistory(
            donor_id=donor.donor_id,
            match_id=match.match_id,
            request_id=match.request_id,
            donated_on=today,
            units=1,
            verified_via=verified_via,
        )
        db.add(row)
        db.flush()  # so the Trust Factor snapshot includes this donation
        snapshot_score(db, row)
        # The donor's certificate of appreciation is issued 8-9 hours from now.
        schedule_certificate(db, row, match.donor_user_id)

    if not db.query(RecipientReceiptHistory).filter_by(match_id=match.match_id).first():
        db.add(
            RecipientReceiptHistory(
                recipient_id=req.recipient_id,
                match_id=match.match_id,
                request_id=match.request_id,
                received_on=today,
                units=1,
            )
        )

    # The donor now starts the rest period, so nothing else they were invited to,
    # or had pledged, can go ahead. Flush first so this match reads as COMPLETED.
    db.flush()
    withdraw_donor_matches(db, match.donor_user_id, include_accepted=True)


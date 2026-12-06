from datetime import date

from sqlalchemy.orm import Session

from controllers.matching_engine import withdraw_donor_matches
from models.donor import DonorProfile
from models.history import DonorDonationHistory, RecipientReceiptHistory
from models.match import DonorMatchResponse
from models.request import BloodRequest


def record_completed_donation(
    db: Session, match: DonorMatchResponse, req: BloodRequest
) -> None:
    """
    Write one row to each history table when a match is completed.
    Idempotent per match (match_id is unique in both tables); caller commits.
    """
    today = date.today()

    donor = (
        db.query(DonorProfile)
        .filter(DonorProfile.user_id == match.donor_user_id)
        .first()
    )
    if donor and not db.query(DonorDonationHistory).filter_by(match_id=match.match_id).first():
        db.add(
            DonorDonationHistory(
                donor_id=donor.donor_id,
                match_id=match.match_id,
                request_id=match.request_id,
                donated_on=today,
                units=1,
            )
        )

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


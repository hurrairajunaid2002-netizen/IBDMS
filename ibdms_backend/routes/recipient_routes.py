from fastapi import APIRouter, Depends
from sqlalchemy.orm import Session

from config.database import get_db
from controllers.blood_compatibility import is_donor_compatible
from controllers.recipient_service import get_or_create_recipient
from middleware.auth_guard import get_current_user
from models.history import RecipientReceiptHistory
from models.match import DonorMatchResponse
from models.request import BloodRequest
from models.user import User

router = APIRouter(prefix="/api/recipient", tags=["Recipient Profile & History"])


@router.get("/history")
def recipient_history(
    db: Session = Depends(get_db),
    current_user: dict = Depends(get_current_user),
):
    """Blood the caller has received (completed donations) plus all of their requests."""
    recipient = get_or_create_recipient(db, current_user["user_id"])
    db.commit()

    received = (
        db.query(RecipientReceiptHistory, User, BloodRequest.blood_group_needed)
        .outerjoin(
            BloodRequest,
            RecipientReceiptHistory.request_id == BloodRequest.request_id,
        )
        .outerjoin(
            DonorMatchResponse,
            RecipientReceiptHistory.match_id == DonorMatchResponse.match_id,
        )
        .outerjoin(User, DonorMatchResponse.donor_user_id == User.user_id)
        .filter(RecipientReceiptHistory.recipient_id == recipient.recipient_id)
        .order_by(
            RecipientReceiptHistory.received_on.desc(),
            RecipientReceiptHistory.receipt_id.desc(),
        )
        .all()
    )
    requests = (
        db.query(BloodRequest)
        .filter(BloodRequest.recipient_id == recipient.recipient_id)
        .order_by(BloodRequest.created_at.desc())
        .all()
    )
    def exchange(user, needed) -> bool:
        return bool(user and needed) and not is_donor_compatible(user.blood_group, needed)

    return {
        "total_received": sum(r.units for r, u, g in received if not exchange(u, g)),
        "received": [
            {
                "receipt_id": r.receipt_id,
                "request_id": r.request_id,
                "received_on": r.received_on.isoformat(),
                "units": r.units,
                "donor_name": u.full_name if u else None,
                "donor_blood_group": u.blood_group if u else None,
                "exchange": exchange(u, g),
            }
            for r, u, g in received
        ],
        "requests": [
            {
                "request_id": q.request_id,
                "blood_group_needed": q.blood_group_needed,
                "units_required": q.units_required,
                "urgency_level": q.urgency_level,
                "status": q.status,
                "created_at": q.created_at.isoformat() if q.created_at else None,
                "closed_at": q.closed_at.isoformat() if q.closed_at else None,
            }
            for q in requests
        ],
    }

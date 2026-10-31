from sqlalchemy import Column, Integer, String, Numeric, Enum, DateTime, Float, ForeignKey, func, select
from sqlalchemy.orm import column_property
from config.database import Base
from models.recipient import RecipientProfile


class BloodRequest(Base):
    __tablename__ = "blood_requests"

    request_id = Column(Integer, primary_key=True, autoincrement=True)
    recipient_id = Column(
        Integer,
        ForeignKey("recipient_profiles.recipient_id", ondelete="CASCADE"),
        nullable=False,
        index=True,
    )
    blood_group_needed = Column(String(5), nullable=False, index=True)
    units_required = Column(Integer, nullable=False)
    urgency_level = Column(Enum("Low", "Medium", "Critical"), nullable=False)
    request_latitude = Column(Numeric(10, 8), nullable=False)
    request_longitude = Column(Numeric(11, 8), nullable=False)

    # Extended status set — Cancelled and Unfulfilled support the escalation engine.
    status = Column(
        Enum("Pending", "Fulfilled", "Cancelled", "Unfulfilled", "Expired"),
        default="Pending",
        index=True,
    )

    # ── Time-staged radius escalation state ──────────────────────────────────
    # current_radius_km: the Haversine search boundary currently in effect.
    # search_updated_at: timestamp of the last radius increment (used by the
    #                    background worker to decide when to escalate again).
    # matched_count:     cached count of donors within current_radius_km.
    current_radius_km = Column(Float, default=5.0, nullable=False)
    search_updated_at = Column(DateTime, nullable=True)
    matched_count = Column(Integer, default=0, nullable=False)

    # ── Agreed meeting blood bank (chosen by the recipient when posting) ──────
    meeting_bank_name = Column(String(200), nullable=True)
    meeting_bank_lat = Column(Numeric(10, 8), nullable=True)
    meeting_bank_lon = Column(Numeric(11, 8), nullable=True)

    # ── Recipient's live location while the request is active ─────────────────
    # Pushed periodically from the recipient's app so an accepted donor can
    # navigate to where the recipient actually is, not just the fixed posting
    # point. Null until the first push; the posting point stays the matching
    # anchor (request_latitude/longitude), which these never change.
    recipient_live_lat = Column(Numeric(10, 8), nullable=True)
    recipient_live_lon = Column(Numeric(11, 8), nullable=True)
    recipient_loc_updated_at = Column(DateTime, nullable=True)

    created_at = Column(DateTime, server_default=func.now())
    closed_at = Column(DateTime, nullable=True)


# Read-only derived user id of the requester (resolved through recipient_profiles),
# so callers can still filter / join on `BloodRequest.recipient_user_id`.
BloodRequest.recipient_user_id = column_property(
    select(RecipientProfile.user_id)
    .where(RecipientProfile.recipient_id == BloodRequest.recipient_id)
    .correlate_except(RecipientProfile)
    .scalar_subquery()
)

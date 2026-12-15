from sqlalchemy import (
    Column,
    Integer,
    Date,
    DateTime,
    ForeignKey,
    String,
    func,
    select,
)
from sqlalchemy.orm import column_property

from config.database import Base
from models.donor import DonorProfile


class DonorDonationHistory(Base):
    """One row per completed donation, from the donor's side."""

    __tablename__ = "donor_donation_history"

    donation_id = Column(Integer, primary_key=True, autoincrement=True)
    donor_id = Column(
        Integer,
        ForeignKey("donor_profiles.donor_id", ondelete="CASCADE"),
        nullable=False,
        index=True,
    )
    # Null for donations imported from before history tracking existed.
    match_id = Column(
        Integer,
        ForeignKey("donor_match_responses.match_id", ondelete="SET NULL"),
        unique=True,
        nullable=True,
    )
    request_id = Column(
        Integer,
        ForeignKey("blood_requests.request_id", ondelete="SET NULL"),
        nullable=True,
        index=True,
    )
    donated_on = Column(Date, nullable=False, index=True)
    units = Column(Integer, nullable=False, default=1)
    # How the donation was confirmed: 'CODE' (donor entered the recipient's
    # 6-digit code) or 'RECIPIENT'. Only 'CODE' counts towards the Trust Factor.
    # Rows from before this column existed are treated as 'CODE'.
    verified_via = Column(String(12), nullable=False, default="CODE", server_default="CODE")
    # The donor's Trust Factor (0-100) right after this donation.
    trust_score_after = Column(Integer, nullable=True)
    created_at = Column(DateTime, server_default=func.now())


class RecipientReceiptHistory(Base):
    """One row per completed donation, from the recipient's side."""

    __tablename__ = "recipient_receipt_history"

    receipt_id = Column(Integer, primary_key=True, autoincrement=True)
    recipient_id = Column(
        Integer,
        ForeignKey("recipient_profiles.recipient_id", ondelete="CASCADE"),
        nullable=False,
        index=True,
    )
    match_id = Column(
        Integer,
        ForeignKey("donor_match_responses.match_id", ondelete="SET NULL"),
        unique=True,
        nullable=True,
    )
    request_id = Column(
        Integer,
        ForeignKey("blood_requests.request_id", ondelete="SET NULL"),
        nullable=True,
        index=True,
    )
    received_on = Column(Date, nullable=False, index=True)
    units = Column(Integer, nullable=False, default=1)
    created_at = Column(DateTime, server_default=func.now())


# Derived from history instead of being stored (and drifting) on donor_profiles.
DonorProfile.last_donation_date = column_property(
    select(func.max(DonorDonationHistory.donated_on))
    .where(DonorDonationHistory.donor_id == DonorProfile.donor_id)
    .correlate_except(DonorDonationHistory)
    .scalar_subquery()
)
DonorProfile.lifetime_donations = column_property(
    select(func.coalesce(func.sum(DonorDonationHistory.units), 0))
    .where(DonorDonationHistory.donor_id == DonorProfile.donor_id)
    .correlate_except(DonorDonationHistory)
    .scalar_subquery()
)

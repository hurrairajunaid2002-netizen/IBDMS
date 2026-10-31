from sqlalchemy import (
    Column,
    Integer,
    Float,
    String,
    Enum,
    DateTime,
    ForeignKey,
    UniqueConstraint,
    func,
)
from config.database import Base


class DonorMatchResponse(Base):
    """
    Per-donor match decision pipeline.

    States
    ------
    FOUND             — donor matched and invited; awaiting the DONOR's accept / decline.
    ACCEPTED          — donor agreed; contact + GPS unlocked for both sides.
    CONTINUED_SEARCH  — legacy (recipient backup); no longer produced.
    REJECTED          — donor declined.
    EXPIRED           — donor did not respond in time, or the request closed.
    COMPLETED         — donation handoff marked complete.
    """

    __tablename__ = "donor_match_responses"
    __table_args__ = (
        UniqueConstraint("request_id", "donor_user_id", name="uq_request_donor"),
    )

    match_id = Column(Integer, primary_key=True, autoincrement=True)
    request_id = Column(
        Integer,
        ForeignKey("blood_requests.request_id", ondelete="CASCADE"),
        nullable=False,
        index=True,
    )
    donor_user_id = Column(
        Integer,
        ForeignKey("users.user_id", ondelete="CASCADE"),
        nullable=False,
        index=True,
    )
    status = Column(
        Enum(
            "FOUND",
            "ACCEPTED",
            "CONTINUED_SEARCH",
            "REJECTED",
            "COMPLETED",
            "EXPIRED",
        ),
        nullable=False,
        default="FOUND",
        index=True,
    )
    distance_km = Column(Float, nullable=False)
    # Deadline for the donor to accept / decline (UTC). Null once answered.
    expires_at = Column(DateTime, nullable=True)
    # One-time hand-off code generated when the donor accepts. The recipient
    # holds it and reads it to the donor at the meeting point; the donor enters
    # it to verify the donation actually happened. Cleared once COMPLETED.
    donation_code = Column(String(10), nullable=True)
    created_at = Column(DateTime, server_default=func.now())
    updated_at = Column(DateTime, server_default=func.now(), onupdate=func.now())

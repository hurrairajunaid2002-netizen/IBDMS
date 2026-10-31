from sqlalchemy import Column, Integer, String, Numeric, DateTime, ForeignKey, func
from config.database import Base


class RecipientProfile(Base):
    """
    Recipient-side counterpart of DonorProfile.

    One row per user who has ever requested blood. Blood requests reference
    this table (recipient_id) instead of users directly, so donor data and
    recipient data live in separate tables, each 1:1 with users.
    """

    __tablename__ = "recipient_profiles"

    recipient_id = Column(Integer, primary_key=True, autoincrement=True)
    user_id = Column(
        Integer,
        ForeignKey("users.user_id", ondelete="CASCADE"),
        unique=True,
        nullable=False,
    )
    hospital_name = Column(String(150), nullable=True)
    default_latitude = Column(Numeric(10, 8), nullable=True)
    default_longitude = Column(Numeric(11, 8), nullable=True)
    created_at = Column(DateTime, server_default=func.now())

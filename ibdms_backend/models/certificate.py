from sqlalchemy import (
    Boolean,
    Column,
    Date,
    DateTime,
    ForeignKey,
    Integer,
    String,
    func,
)

from config.database import Base


class DonationCertificate(Base):
    """
    One "Certificate of Appreciation" per completed donation.

    A row is created (PENDING) the moment the donation is recorded, with the
    time it is due.  A background worker issues it (ISSUED) at that time and
    emails it.  The donor's name and blood group are copied here so the
    certificate never changes if the profile is edited later.
    """

    __tablename__ = "donation_certificates"

    certificate_id = Column(Integer, primary_key=True, autoincrement=True)
    donation_id = Column(
        Integer,
        ForeignKey("donor_donation_history.donation_id", ondelete="CASCADE"),
        unique=True,
        nullable=False,
    )
    donor_user_id = Column(
        Integer,
        ForeignKey("users.user_id", ondelete="CASCADE"),
        nullable=False,
        index=True,
    )
    # e.g. IBDMS-2026-00427 (set right after the row gets its id).
    certificate_no = Column(String(24), unique=True, nullable=True)
    donor_name = Column(String(100), nullable=False)
    blood_group = Column(String(5), nullable=True)
    donated_on = Column(Date, nullable=False)

    # PENDING -> ISSUED.  For a PENDING row `send_at` is when it becomes due;
    # for an ISSUED row that was not emailed yet it is the next retry time.
    status = Column(String(10), nullable=False, default="PENDING", index=True)
    send_at = Column(DateTime, nullable=False, index=True)
    issued_on = Column(Date, nullable=True)
    emailed = Column(Boolean, nullable=False, default=False)
    attempts = Column(Integer, nullable=False, default=0)
    last_error = Column(String(255), nullable=True)
    created_at = Column(DateTime, server_default=func.now())

from sqlalchemy import Column, Integer, Numeric, Enum, Boolean, Date, ForeignKey, select
from sqlalchemy.orm import column_property
from config.database import Base
from models.user import User

class DonorProfile(Base):
    __tablename__ = "donor_profiles"
    
    donor_id = Column(Integer, primary_key=True, autoincrement=True)
    user_id = Column(Integer, ForeignKey("users.user_id", ondelete="CASCADE"), unique=True, nullable=False)
    gps_latitude = Column(Numeric(10, 8), nullable=False)
    gps_longitude = Column(Numeric(11, 8), nullable=False)
    weight_kg = Column(Numeric(5, 2), nullable=False)
    dob = Column(Date, nullable=False)
    haemoglobin_level = Column(Numeric(4, 2), nullable=False)
    availability_status = Column(Enum('Active', 'Inactive', 'Locked'), default='Active', index=True)
    is_locked = Column(Boolean, default=False)
    lock_expiry_date = Column(Date, nullable=True)
    # Date the donor last passed the medical questionnaire.
    screened_on = Column(Date, nullable=True)
    # True once an administrator has checked the date of birth against ID.
    dob_verified = Column(Boolean, nullable=False, default=False)


# Blood group is a property of the person, stored once on users.blood_group.
# Read-only here so existing `DonorProfile.blood_group` filters / reads keep working.
DonorProfile.blood_group = column_property(
    select(User.blood_group)
    .where(User.user_id == DonorProfile.user_id)
    .correlate_except(User)
    .scalar_subquery()
)

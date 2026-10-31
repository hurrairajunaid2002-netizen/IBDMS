from typing import Optional

from pydantic import BaseModel, Field, field_validator

from controllers.blood_compatibility import normalize_blood_group


class BloodRequestCreateSchema(BaseModel):
    blood_group_needed: str = Field(..., min_length=2, max_length=5)
    units_required: int = Field(..., ge=1)
    urgency_level: str = Field(..., description="Low, Medium, or Critical")
    request_latitude: float
    request_longitude: float
    # Optional meeting blood bank the recipient picked when posting.
    meeting_bank_name: Optional[str] = Field(None, max_length=200)
    meeting_bank_lat: Optional[float] = None
    meeting_bank_lon: Optional[float] = None

    @field_validator("blood_group_needed")
    @classmethod
    def sanitize_blood_group(cls, v: str) -> str:
        normalized = normalize_blood_group(v)
        if not normalized:
            raise ValueError(
                "Invalid blood group. Use A+, A-, B+, B-, AB+, AB-, O+, or O-."
            )
        return normalized


class RecipientLocationSchema(BaseModel):
    """Recipient's live GPS, pushed while their request is active."""

    gps_latitude: float
    gps_longitude: float
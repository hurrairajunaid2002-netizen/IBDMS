from typing import List, Optional
from pydantic import BaseModel, Field


class TrustDTO(BaseModel):
    """Donor Trust Factor — derived from verified donations (display only)."""

    score: int = 0  # 0-100 (%)
    level: str = "New Donor"
    verified_donations: int = 0
    next_level: Optional[str] = None
    donations_to_next: Optional[int] = None


class DiscoveryDonorDTO(BaseModel):
    """Phase 1 — non-sensitive discovery payload (FOUND / CONTINUED_SEARCH)."""

    match_id: int
    donor_alias: str
    blood_group: str
    distance_km: float
    distance_label: str = ""
    status: str = "FOUND"
    requires_decision: bool = False
    respond_seconds_left: Optional[int] = None
    trust: Optional[TrustDTO] = None


class MatchOverviewDTO(BaseModel):
    """Recipient decision card — no phone or exact GPS."""

    match_id: int
    request_id: int
    donor_alias: str
    blood_group: str
    distance_km: float
    distance_label: str
    status: str
    requires_decision: bool = False
    respond_seconds_left: Optional[int] = None
    trust: Optional[TrustDTO] = None


class AuthorizedDonorDTO(BaseModel):
    """Phase 2 — revealed only after ACCEPTED."""

    match_id: int
    donor_alias: str
    blood_group: str
    distance_km: float
    status: str
    full_name: str
    phone: Optional[str] = None
    email: Optional[str] = None
    # Patient / request location (used by the donor for directions to the patient).
    request_latitude: Optional[float] = None
    request_longitude: Optional[float] = None
    # Donor's current location (used by the recipient for directions to the donor).
    donor_latitude: Optional[float] = None
    donor_longitude: Optional[float] = None
    # Agreed meeting blood bank (shown to both sides for directions).
    meeting_bank_name: Optional[str] = None
    meeting_bank_lat: Optional[float] = None
    meeting_bank_lon: Optional[float] = None
    # Hand-off verification code — shown ONLY to the recipient, who reads it to
    # the donor at the meeting point. Never included in the donor-facing payload.
    donation_code: Optional[str] = None
    exchange: bool = False  # replacement donor: blood not for this patient
    trust: Optional[TrustDTO] = None


class DiscoveryRequestDTO(BaseModel):
    """Phase 1 — donor-facing nearby request card."""

    request_id: int
    blood_group_needed: str
    units_required: int
    urgency_level: str
    distance_km: float
    distance_label: str
    status: str
    match_id: Optional[int] = None
    match_status: Optional[str] = None
    respond_seconds_left: Optional[int] = None
    can_donate: bool = True  # viewer's blood group is compatible


class BloodRequestStatusDTO(BaseModel):
    request_id: int
    status: str
    current_radius_km: float
    next_radius_km: float
    seconds_until_expansion: int
    matched_count: int
    matched_donors: List[DiscoveryDonorDTO]
    units_required: int
    blood_group_needed: str
    compatible_donor_groups: List[str] = Field(default_factory=list)
    urgency_level: str
    created_at: Optional[str] = None


class BloodRequestLiveDTO(BloodRequestStatusDTO):
    """Live poll response — includes delta events for instant UI pop-ups."""

    new_match_events: List[DiscoveryDonorDTO] = Field(default_factory=list)


class BloodRequestCreateResponseDTO(BaseModel):
    request_id: int
    status: str
    current_radius_km: float
    next_radius_km: float
    seconds_until_expansion: int
    matched_count: int
    matched_donors: List[DiscoveryDonorDTO]
    units_required: int
    blood_group_needed: str
    compatible_donor_groups: List[str] = Field(default_factory=list)
    urgency_level: str


class AlertFeedItemDTO(BaseModel):
    alert_id: str
    alert_type: str
    title: str
    message: str
    match_id: Optional[int] = None
    request_id: Optional[int] = None
    status: str
    blood_group: Optional[str] = None
    can_donate: bool = True  # viewer's blood group is compatible
    distance_km: Optional[float] = None
    respond_seconds_left: Optional[int] = None
    created_at: Optional[str] = None
    payload: Optional[dict] = None


class AlertFeedDTO(BaseModel):
    count: int
    alerts: List[AlertFeedItemDTO]
    new_alerts: List[AlertFeedItemDTO] = Field(default_factory=list)
    polled_at: str


class MatchActionResponseDTO(BaseModel):
    match_id: int
    status: str
    message: str
    overview: Optional[MatchOverviewDTO] = None
    authorized: Optional[AuthorizedDonorDTO] = None
    recipient_contact: Optional[dict] = None
    search_continues: bool = False
    # Donor's refreshed Trust Factor, returned when a donation was just recorded.
    trust: Optional[TrustDTO] = None


class NearbyRequestsDTO(BaseModel):
    count: int
    requests: List[DiscoveryRequestDTO]


class MatchActionSchema(BaseModel):
    note: Optional[str] = Field(None, max_length=500)


class VerifyDonationSchema(BaseModel):
    """Donor submits the code the recipient gave them at the meeting point."""

    code: str = Field(min_length=4, max_length=10)

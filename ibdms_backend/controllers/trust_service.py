"""
Donor Trust Factor
==================
A transparent, display-only measure of a donor's proven track record.

  score = min(100, 20 x verified donations)   (5 verified donations = 100 %)

A donation counts only when the donor proved the hand-off with the recipient's
6-digit code (``verified_via == 'CODE'``). Donations confirmed any other way
are still kept in the history but do not raise the score.

The score is always *derived* from donor_donation_history, never stored as an
editable number, so it cannot drift from the records. Each history row also
keeps a snapshot (``trust_score_after``) so the donor's history shows how the
score grew.

The Trust Factor is for information only. It must never influence donor
eligibility, who is alerted, or matching order: medical safety comes from
screening and the donation interval, not from this score.
"""

from __future__ import annotations

from typing import Dict, Iterable, List, Optional

from sqlalchemy import func
from sqlalchemy.orm import Session

from models.donor import DonorProfile
from models.history import DonorDonationHistory

POINTS_PER_DONATION = 20
MAX_DONATIONS = 5  # 5 x 20 = 100 %

# How a donation was confirmed.
VERIFIED_BY_CODE = "CODE"
VERIFIED_BY_RECIPIENT = "RECIPIENT"
COUNTED_METHODS = (VERIFIED_BY_CODE,)

# (minimum verified donations, level name), highest first.
_LEVELS = (
    (5, "Trusted Donor"),
    (3, "Established Donor"),
    (1, "Verified Donor"),
    (0, "New Donor"),
)


def level_for(verified: int) -> str:
    for minimum, name in _LEVELS:
        if verified >= minimum:
            return name
    return "New Donor"


def trust_from_count(verified: int) -> dict:
    """Build the full trust payload for a number of verified donations."""
    verified = max(0, int(verified or 0))
    score = min(100, verified * POINTS_PER_DONATION)

    next_level: Optional[str] = None
    to_next: Optional[int] = None
    for minimum, name in reversed(_LEVELS):  # ascending thresholds
        if minimum > verified:
            next_level, to_next = name, minimum - verified
            break

    return {
        "score": score,
        "level": level_for(verified),
        "verified_donations": verified,
        "next_level": next_level,
        "donations_to_next": to_next,
    }


def verified_counts(db: Session, donor_ids: Iterable[int]) -> Dict[int, int]:
    """Verified donations per donor_id, in one query. Missing donors map to 0."""
    ids = [int(i) for i in donor_ids if i is not None]
    if not ids:
        return {}
    rows = (
        db.query(DonorDonationHistory.donor_id, func.count(DonorDonationHistory.donation_id))
        .filter(
            DonorDonationHistory.donor_id.in_(ids),
            DonorDonationHistory.verified_via.in_(COUNTED_METHODS),
        )
        .group_by(DonorDonationHistory.donor_id)
        .all()
    )
    counts = {i: 0 for i in ids}
    counts.update({donor_id: int(n) for donor_id, n in rows})
    return counts


def trust_for_donor_ids(db: Session, donor_ids: Iterable[int]) -> Dict[int, dict]:
    return {d: trust_from_count(n) for d, n in verified_counts(db, donor_ids).items()}


def trust_for_user_ids(db: Session, user_ids: Iterable[int]) -> Dict[int, dict]:
    """Trust payload keyed by user_id (donors only; non-donors are omitted)."""
    uids = [int(u) for u in user_ids if u is not None]
    if not uids:
        return {}
    pairs = (
        db.query(DonorProfile.user_id, DonorProfile.donor_id)
        .filter(DonorProfile.user_id.in_(uids))
        .all()
    )
    by_donor = trust_for_donor_ids(db, [d for _, d in pairs])
    return {u: by_donor[d] for u, d in pairs if d in by_donor}


def trust_for_donor(db: Session, donor_id: int) -> dict:
    return trust_for_donor_ids(db, [donor_id]).get(donor_id, trust_from_count(0))


def snapshot_score(db: Session, row: DonorDonationHistory) -> None:
    """Record the donor's score as of this donation on its history row."""
    row.trust_score_after = trust_for_donor(db, row.donor_id)["score"]


def backfill_snapshots(db: Session) -> int:
    """
    One-time, idempotent: give every history row without a snapshot the score
    the donor had at that point (running count of verified donations, oldest
    first). Returns the number of rows updated. Caller commits.
    """
    rows: List[DonorDonationHistory] = (
        db.query(DonorDonationHistory)
        .order_by(
            DonorDonationHistory.donor_id,
            DonorDonationHistory.donated_on,
            DonorDonationHistory.donation_id,
        )
        .all()
    )
    running: Dict[int, int] = {}
    updated = 0
    for row in rows:
        if row.verified_via in COUNTED_METHODS:
            running[row.donor_id] = running.get(row.donor_id, 0) + 1
        if row.trust_score_after is None:
            row.trust_score_after = min(
                100, running.get(row.donor_id, 0) * POINTS_PER_DONATION
            )
            updated += 1
    return updated

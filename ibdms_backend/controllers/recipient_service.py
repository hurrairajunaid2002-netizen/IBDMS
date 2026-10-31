from sqlalchemy.orm import Session

from models.recipient import RecipientProfile


def get_or_create_recipient(db: Session, user_id: int) -> RecipientProfile:
    """Return the user's RecipientProfile, creating it on first use (flushed, not committed)."""
    profile = (
        db.query(RecipientProfile)
        .filter(RecipientProfile.user_id == user_id)
        .first()
    )
    if profile:
        return profile
    profile = RecipientProfile(user_id=user_id)
    db.add(profile)
    db.flush()
    return profile

"""
Per-user chatbot memory. Every query here is filtered by the user_id taken from
the verified login token, never by an identifier supplied by the client.
"""

from __future__ import annotations

import re
from datetime import datetime, timedelta
from typing import Optional

from sqlalchemy.orm import Session

from controllers import chat_followups
from models.chat import ChatConversation, ChatMessage
from models.user import User

RESUME_HOURS = 6      # an idle chat older than this is not silently continued
RETENTION_DAYS = 30   # chats are deleted this long after their last message
_RECENT_TURNS = 6     # messages given to the AI model word for word
_SHOWN_MESSAGES = 40  # messages returned to the chat screen
_CHAT_ONLY = ("smalltalk", "closing", "farewell", "declined", "fallback")  # replies that offer no content


def first_name(db: Session, user_id: int) -> Optional[str]:
    user = db.query(User).filter(User.user_id == user_id).first()
    if not user or not (user.full_name or "").strip():
        return None
    # Letters only: the name is placed in the AI prompt.
    name = re.sub(r"[^\w'\-]", "", user.full_name.split()[0])[:30]
    return name or None


def _delete(db: Session, conversation_ids: list[int]) -> None:
    if not conversation_ids:
        return
    for model in (ChatMessage, ChatConversation):
        db.query(model).filter(model.conversation_id.in_(conversation_ids)).delete(
            synchronize_session=False
        )


def purge_expired(db: Session) -> None:
    cutoff = datetime.utcnow() - timedelta(days=RETENTION_DAYS)
    _delete(db, [
        cid for (cid,) in db.query(ChatConversation.conversation_id)
        .filter(ChatConversation.updated_at < cutoff)
    ])
    db.commit()


def delete_all(db: Session, user_id: int) -> None:
    _delete(db, [
        cid for (cid,) in db.query(ChatConversation.conversation_id)
        .filter(ChatConversation.user_id == user_id)
    ])
    db.commit()


def _latest(db: Session, user_id: int) -> Optional[ChatConversation]:
    return (
        db.query(ChatConversation)
        .filter(ChatConversation.user_id == user_id)
        .order_by(ChatConversation.conversation_id.desc())
        .first()
    )


def _is_live(conversation: Optional[ChatConversation]) -> bool:
    return bool(
        conversation
        and not conversation.closed
        and conversation.updated_at >= datetime.utcnow() - timedelta(hours=RESUME_HOURS)
    )


def start_new(db: Session, user_id: int) -> None:
    latest = _latest(db, user_id)
    if latest:
        latest.closed = True
        db.commit()


def _messages(db: Session, conversation: ChatConversation) -> list[ChatMessage]:
    return (
        db.query(ChatMessage)
        .filter(ChatMessage.conversation_id == conversation.conversation_id)
        .order_by(ChatMessage.message_id)
        .all()
    )


def screen_messages(db: Session, user_id: int) -> list[dict]:
    """The live chat, for the screen to show when the user returns."""
    latest = _latest(db, user_id)
    if not _is_live(latest):
        return []
    return [
        {"role": m.role, "content": m.content}
        for m in _messages(db, latest)[-_SHOWN_MESSAGES:]
    ]


def load_context(db: Session, user_id: int) -> dict:
    """What the assistant needs to understand the next message."""
    context = {"name": first_name(db, user_id), "history": []}
    latest = _latest(db, user_id)
    if latest is None:
        return context
    if not _is_live(latest):
        # Offered back to the user, but not continued unless they say yes.
        if not latest.closed:
            context["previous_topic"] = latest.topic
            context["previous_kind"] = latest.topic_kind
        return context

    rows = _messages(db, latest)
    # Replies built from account data never go to the outside AI service.
    safe = [m for m in rows if m.source != "personal"]
    context["topic"] = latest.topic
    context["kind"] = latest.topic_kind
    context["history"] = [
        {"role": m.role, "content": m.content} for m in safe[-_RECENT_TURNS:]
    ]
    context["shown"] = [m.content for m in rows if m.role == "assistant"]
    replies = [m for m in rows if m.role == "assistant"]
    if replies:
        context["last_reply"] = replies[-1].content
        context["closed"] = replies[-1].source in ("closing", "farewell")
        context["declined"] = replies[-1].source == "declined"
    for m in reversed(replies):
        if m.source not in _CHAT_ONLY:
            if m.source != "personal":
                context["offer"] = chat_followups.offer_in(m.content)
            break
    earlier = [
        m.content[:80] for m in safe[:-_RECENT_TURNS]
        if m.role == "user" and len(m.content.split()) > 2
    ]
    if earlier:
        context["summary"] = "; ".join(earlier[-8:])
    return context


def record(db: Session, user_id: int, message: str, result: dict) -> None:
    conversation = _latest(db, user_id)
    if not _is_live(conversation):
        conversation = ChatConversation(user_id=user_id)
        db.add(conversation)
        db.flush()
    conversation.updated_at = datetime.utcnow()
    if result.get("topic"):
        conversation.topic = result["topic"][:500]
        conversation.topic_kind = result.get("kind")
    db.add(ChatMessage(conversation_id=conversation.conversation_id,
                       role="user", content=message[:1000]))
    db.add(ChatMessage(conversation_id=conversation.conversation_id,
                       role="assistant", content=result["response"][:8000],
                       source=result.get("source")))
    db.commit()

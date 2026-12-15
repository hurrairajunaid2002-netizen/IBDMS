from typing import Optional

import jwt
from fastapi import APIRouter, Depends
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from pydantic import BaseModel, Field
from sqlalchemy.orm import Session

from config.database import get_db
from controllers import chat_memory
from controllers.assistant import DEFAULT_SUGGESTIONS, answer
from middleware.auth_guard import ALGORITHM, SECRET_KEY, get_current_user

router = APIRouter(prefix="/api/chatbot", tags=["AI Conversational Agent Pipeline"])

# Login is optional: visitors get project help, signed-in users also get
# answers about their own requests, eligibility and history.
_optional_bearer = HTTPBearer(auto_error=False)


def _optional_user_id(
    credentials: Optional[HTTPAuthorizationCredentials] = Depends(_optional_bearer),
) -> Optional[int]:
    if credentials is None:
        return None
    try:
        payload = jwt.decode(credentials.credentials, SECRET_KEY, algorithms=[ALGORITHM])
        sub = payload.get("sub")
        return int(sub) if sub is not None else None
    except (jwt.PyJWTError, ValueError):
        return None


class ChatHistoryTurn(BaseModel):
    role: str = Field(..., max_length=20)
    content: str = Field(..., max_length=2000)


class ChatMessageSchema(BaseModel):
    message: str = Field(..., max_length=1000)
    history: list[ChatHistoryTurn] = Field(default_factory=list, max_length=12)


@router.get("/query")
def chat_get(
    user_message: str,
    db: Session = Depends(get_db),
    user_id: Optional[int] = Depends(_optional_user_id),
):
    """Legacy GET endpoint — preserved for compatibility."""
    return {"reply": answer(user_message, db, user_id)["response"]}


@router.get("/suggestions")
def chat_suggestions():
    """Starter questions for the chat widget."""
    return {"suggestions": DEFAULT_SUGGESTIONS}


@router.get("/history")
def chat_history(
    db: Session = Depends(get_db),
    current_user: dict = Depends(get_current_user),
):
    """The caller's own live chat, plus their first name for the greeting."""
    user_id = current_user["user_id"]
    chat_memory.purge_expired(db)
    return {
        "name": chat_memory.first_name(db, user_id),
        "messages": chat_memory.screen_messages(db, user_id),
    }


@router.post("/new")
def chat_new(
    db: Session = Depends(get_db),
    current_user: dict = Depends(get_current_user),
):
    chat_memory.start_new(db, current_user["user_id"])
    return {"ok": True}


@router.delete("/history")
def chat_delete(
    db: Session = Depends(get_db),
    current_user: dict = Depends(get_current_user),
):
    chat_memory.delete_all(db, current_user["user_id"])
    return {"ok": True}


@router.post("/message")
def chat_post(
    payload: ChatMessageSchema,
    db: Session = Depends(get_db),
    user_id: Optional[int] = Depends(_optional_user_id),
):
    """
    Project assistant. Scope guard + phrase retrieval over the IBDMS knowledge
    base, plus account-aware answers when a valid Bearer token is supplied.

    Signed-in users have their own saved chat memory; the client's history is
    ignored for them. Visitors keep context only from what they send.
    """
    if user_id is not None and chat_memory.first_name(db, user_id) is None:
        user_id = None  # account no longer exists
    message = payload.message.strip()
    if user_id is None:
        history = [turn.model_dump() for turn in payload.history]
        result = answer(message, db, None, history)
    else:
        chat_memory.purge_expired(db)
        context = chat_memory.load_context(db, user_id)
        result = answer(message, db, user_id, context["history"], context)
        if message:
            chat_memory.record(db, user_id, message, result)
    return {
        "reply": result["response"],
        "in_scope": result["in_scope"],
        "confidence": result["confidence"],
        "suggestions": result["suggestions"],
        "source": result["source"],
    }

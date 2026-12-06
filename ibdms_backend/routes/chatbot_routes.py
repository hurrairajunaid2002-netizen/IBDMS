from typing import Optional

import jwt
from fastapi import APIRouter, Depends
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from pydantic import BaseModel, Field
from sqlalchemy.orm import Session

from config.database import get_db
from controllers.assistant import DEFAULT_SUGGESTIONS, answer
from middleware.auth_guard import ALGORITHM, SECRET_KEY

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


@router.post("/message")
def chat_post(
    payload: ChatMessageSchema,
    db: Session = Depends(get_db),
    user_id: Optional[int] = Depends(_optional_user_id),
):
    """
    Project assistant. Scope guard + phrase retrieval over the IBDMS knowledge
    base, plus account-aware answers when a valid Bearer token is supplied.
    """
    history = [turn.model_dump() for turn in payload.history]
    result = answer(payload.message, db, user_id, history)
    return {
        "reply": result["response"],
        "in_scope": result["in_scope"],
        "confidence": result["confidence"],
        "suggestions": result["suggestions"],
        "source": result["source"],
    }

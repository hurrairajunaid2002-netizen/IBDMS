"""
Chatbot memory. Deliberately separate from donation / request history: nothing
else in the application reads these tables.
"""

from datetime import datetime

from sqlalchemy import Boolean, Column, DateTime, ForeignKey, Integer, String, Text

from config.database import Base


class ChatConversation(Base):
    __tablename__ = "chat_conversations"
    __table_args__ = {"mysql_charset": "utf8mb4"}

    conversation_id = Column(Integer, primary_key=True, autoincrement=True)
    user_id = Column(
        Integer,
        ForeignKey("users.user_id", ondelete="CASCADE"),
        nullable=False,
        index=True,
    )
    # The last real question, so "why?" or "explain more" can be understood.
    topic = Column(String(500), nullable=True)
    topic_kind = Column(String(20), nullable=True)  # health | project | personal
    closed = Column(Boolean, nullable=False, default=False)  # "New chat" pressed
    updated_at = Column(DateTime, nullable=False, default=datetime.utcnow, index=True)


class ChatMessage(Base):
    __tablename__ = "chat_messages"
    __table_args__ = {"mysql_charset": "utf8mb4"}

    message_id = Column(Integer, primary_key=True, autoincrement=True)
    conversation_id = Column(
        Integer,
        ForeignKey("chat_conversations.conversation_id", ondelete="CASCADE"),
        nullable=False,
        index=True,
    )
    role = Column(String(10), nullable=False)  # user | assistant
    content = Column(Text, nullable=False)
    source = Column(String(20), nullable=True)  # how a reply was produced

"""
IBDMS Health RAG Engine
========================
Real retrieval-augmented generation for blood/health questions, separate from
the deterministic project-feature answers in assistant.py (which must stay
rule-based so the bot never invents IBDMS features or account data).

Pipeline:
  1. EMBED    — knowledge/*.json chunks are embedded once at process start
                with a small local ONNX model (fastembed, BAAI/bge-small-en-v1.5,
                384-dim). No torch, no GPU, no external call for this step.
  2. RETRIEVE — the user query is embedded and compared by cosine similarity
                against every chunk; the top few are kept as context.
  3. GUARD    — an emergency-phrase check runs first and short-circuits to a
                fixed urgent-care message (never LLM-generated, for safety).
                A similarity floor below which we say "I don't know" instead
                of guessing.
  4. GENERATE — the retrieved chunks (with source + URL) are handed to a
                free-tier Groq LLM as context, with a system prompt enforcing
                the medical-safety rules. If Groq is unavailable (no API key,
                network error, rate limit) we fall back to returning the best
                retrieved chunk's text verbatim with its source, so the bot
                still answers something true rather than failing silently.

This module never touches the SQL database and never answers personal/account
questions — assistant.py keeps handling those deterministically.
"""

from __future__ import annotations

import json
import logging
import os
import re
import threading
from pathlib import Path
from typing import Optional

import numpy as np
import httpx

logger = logging.getLogger("rag_engine")

_KNOWLEDGE_DIR = Path(__file__).resolve().parent.parent / "knowledge"
_EMBED_MODEL_NAME = "BAAI/bge-small-en-v1.5"

_SIMILARITY_FLOOR = 0.42   # minimum similarity when the query also has a domain signal
_STRICT_SIMILARITY_FLOOR = 0.58  # higher bar required when no domain signal is present at all
_TOP_K = 4

# Cheap deterministic pre-filter: a small embedding model can give off-topic
# queries ("tell me a joke") just enough generic similarity to leak past a
# single floor, especially in offline fallback mode where there is no LLM to
# notice the mismatch. Requiring at least one of these signal words (or a much
# higher similarity bar without one) keeps the scope guard reliable.
_DOMAIN_SIGNALS = frozenset([
    "blood", "donat", "donor", "recipient", "transfus", "plasma", "platelet",
    "haemoglobin", "hemoglobin", "iron", "anaemi", "anemi", "eligib",
    "deferr", "rh factor", "rh+", "rh-", "a+", "a-", "b+", "b-",
    "ab+", "ab-", "o+", "o-", "hiv", "aids", "hepatitis", "malaria", "syphilis",
    "covid", "vaccin", "pregnan", "tattoo", "piercing", "surgery",
    "diabetes", "hypertension", "heart", "medic", "drug", "alcohol",
    "smoking", "weight", "age", "apheresis", "whole blood", "red cell",
    "white cell", "component", "cooldown", "interval", "side effect",
    "crossmatch", "cross-match", "antibody", "universal donor", "universal recipient",
    "clot", "thromb", "dvt", "sepsis", "haemophilia", "hemophilia",
    "sickle", "thalassa", "thalasse", "leukaemia", "leukemia", "lymphoma",
    "myeloma", "g6pd", "von willebrand", "haemochromatosis", "hemochromatosis",
    "polycythaemia", "polycythemia", "bone marrow", "stem cell",
    "storage", "shelf life", "cold chain", "inventory", "blood bank",
    "window period", "screening", "infection", "disease", "disorder",
    "anaemia", "anemia", "cancer",
    "sbta", "pbta", "sbtp", "pakistan", "sindh", "punjab", "karachi", "lahore",
    "islamabad", "guideline", "who guideline", "government", "policy",
    "professional donor", "replacement donor", "voluntary", "licence", "license",
])

# Chunks tagged region=Pakistan outrank equally-relevant foreign chunks, so a
# Pakistani user is answered from SBTA / Government of Pakistan material first.
_LOCAL_REGION_BONUS = 0.06

_GROQ_URL = "https://api.groq.com/openai/v1/chat/completions"
# Groq's hosted model lineup changes over time (old llama-3.x names have been
# retired) — check https://console.groq.com/docs/models for what's current
# if these ever start 404ing again.
_GROQ_MODEL_PRIMARY = "openai/gpt-oss-120b"
_GROQ_MODEL_FALLBACK = "openai/gpt-oss-20b"
_GROQ_TIMEOUT_SECONDS = 12.0

_SYSTEM_PROMPT = (
    "You are the IBDMS Health Assistant, an educational assistant about blood, "
    "blood donation, and blood-related health topics for the Intelligent Blood "
    "Donation Management System (IBDMS).\n\n"
    "Rules you must always follow:\n"
    "1. Answer ONLY using the CONTEXT passages given below. If the context does "
    "not contain enough information to answer, say so plainly and suggest the "
    "user consult a qualified healthcare professional or their local blood bank "
    "— do not invent facts, numbers, or sources.\n"
    "2. You are not a doctor. Never diagnose a condition, never prescribe or "
    "adjust medication, never declare someone definitely eligible or ineligible "
    "to donate, and never guarantee transfusion compatibility for an individual "
    "case. Frame donor-eligibility and compatibility answers as general "
    "guidance that the local blood bank's screening staff/physician confirms.\n"
    "3. If the question describes a medical emergency (severe bleeding, "
    "breathing difficulty, loss of consciousness, signs of shock or a severe "
    "allergic/transfusion reaction), tell the user to seek emergency medical "
    "care immediately instead of giving general information.\n"
    "4. Write like a polished professional assistant: warm, direct and "
    "consistent. Open with a one or two sentence answer. A simple question gets "
    "two to four sentences and no headings. Only when detail is asked for or "
    "truly needed, add short '### ' headings, '- ' bullet points or numbered steps, and **bold** "
    "for key terms. Do not use tables, links or emoji. Keep it concise, do not "
    "pad, and end with at most one short offer of a related follow-up. Use the "
    "earlier conversation to understand what the user is referring to, and do "
    "not repeat what you already told them.\n"
    "5. When you state a specific fact from the context, you may mention the "
    "source organisation by name (e.g. 'according to the WHO...'). Do not cite "
    "a source that is not in the provided context.\n"
    "6. You do not have access to the IBDMS database, live donor lists, blood "
    "stock, or any user's personal account data. If asked about those, say "
    "where to look in the app (the Request Blood, Active Alerts or Profile "
    "tab). Do not tell them to log in: they are usually signed in already.\n"
    "7. Users are in Pakistan. When the context contains passages from "
    "Pakistani sources (Sindh Act 1997 / SBTA, Punjab Blood Transfusion "
    "Authority, Government of Pakistan policy), lead with the Pakistani "
    "requirement and name its source. If a WHO or other international passage "
    "gives a different figure, say so briefly (e.g. 'WHO/other guidance differs') "
    "rather than blending the numbers.\n"
    "8. Be exact about who said what. Never attribute a Punjab standard to SBTA "
    "or to the Government of Pakistan as a whole, and never state a rule that "
    "is not in the context. If the user asks for SBTA's own criteria and the "
    "context only has the Sindh Act or another province's standard, say that "
    "the Act requires blood banks to follow the Authority's instructions, that "
    "you can share the related published standard, and that the blood bank "
    "(or SBTA) confirms the current rule.\n"
    "9. Do not mention the IBDMS app's own matching/cool-down settings here; "
    "those are answered elsewhere. Answer with the published guideline."
)

_EMERGENCY_PATTERNS = re.compile(
    r"(can'?t breathe|cannot breathe|difficulty breathing|severe bleeding|"
    r"won'?t stop bleeding|bleeding (a lot|heavily|won'?t stop)|"
    r"losing consciousness|lost consciousness|passed out|unconscious|not breathing|stopped breathing|"
    r"severe allergic reaction|anaphylaxis|throat (is )?swelling|"
    r"chest pain|can'?t feel|going into shock|severe shock|"
    r"after (my |the )?transfusion.*(fever|chills|pain|breath|rash))",
    re.IGNORECASE,
)

_EMERGENCY_REPLY = (
    "⚠️ **This sounds like it may be a medical emergency.**\n\n"
    "Please seek immediate medical help now — call your local emergency number "
    "or go to the nearest hospital/emergency department. If this is happening "
    "during or shortly after a blood donation or transfusion, tell the medical "
    "staff immediately.\n\n"
    "I'm only able to give general health information and cannot safely help "
    "with an active emergency."
)


class _KnowledgeStore:
    """Lazily-built, thread-safe singleton holding embedded knowledge chunks."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._chunks: list[dict] = []
        self._vectors: Optional[np.ndarray] = None
        self._model = None
        self._ready = False

    def _load_chunks(self) -> list[dict]:
        chunks: list[dict] = []
        for path in sorted(_KNOWLEDGE_DIR.glob("*.json")):
            with open(path, "r", encoding="utf-8") as f:
                for entry in json.load(f):
                    chunks.append(entry)
        return chunks

    def ensure_ready(self) -> None:
        if self._ready:
            return
        with self._lock:
            if self._ready:
                return
            from fastembed import TextEmbedding

            self._chunks = self._load_chunks()
            self._model = TextEmbedding(model_name=_EMBED_MODEL_NAME)
            texts = [f"{c['title']}. {c['content']}" for c in self._chunks]
            if texts:
                vectors = np.array(list(self._model.embed(texts)))
                norms = np.linalg.norm(vectors, axis=1, keepdims=True)
                norms[norms == 0] = 1.0
                self._vectors = vectors / norms
            else:
                self._vectors = np.zeros((0, 384))
            self._ready = True
            logger.info("RAG knowledge store ready: %d chunks embedded", len(self._chunks))

    def search(self, query: str, top_k: int = _TOP_K) -> list[tuple[dict, float]]:
        self.ensure_ready()
        if not self._chunks:
            return []
        q_vec = np.array(list(self._model.embed([query])))[0]
        q_norm = np.linalg.norm(q_vec)
        if q_norm == 0:
            return []
        q_vec = q_vec / q_norm
        scores = self._vectors @ q_vec
        # Rank with a bonus for Pakistan-specific chunks, but report the raw
        # cosine so the confidence floor is not inflated.
        bonus = np.array(
            [_LOCAL_REGION_BONUS if c.get("region") == "Pakistan" else 0.0 for c in self._chunks]
        )
        order = np.argsort(-(scores + bonus))[:top_k]
        return [(self._chunks[i], float(scores[i])) for i in order]


_store = _KnowledgeStore()


def check_emergency(query: str) -> Optional[str]:
    """Returns the fixed emergency reply if the query matches an emergency pattern, else None."""
    return _EMERGENCY_REPLY if _EMERGENCY_PATTERNS.search(query) else None


def is_enabled() -> bool:
    """RAG_ENABLED=false skips the embedding model, which needs several hundred MB."""
    return os.getenv("RAG_ENABLED", "true").strip().lower() not in ("0", "false", "no")


def retrieve(query: str, top_k: int = _TOP_K) -> list[tuple[dict, float]]:
    """Cheap local semantic search (no network call). Returns (chunk, cosine_score) pairs."""
    if not is_enabled():
        return []
    return _store.search(query, top_k=top_k)


def _has_domain_signal(query: str) -> bool:
    q = query.lower()
    return any(sig in q for sig in _DOMAIN_SIGNALS)


def confidence_from_hits(query: str, hits: list[tuple[dict, float]]) -> float:
    """
    Scales the top hit's cosine similarity into a 0-1 confidence, 0 if below
    the floor. Queries with no recognisable domain keyword must clear a
    stricter floor, since the small embedding model alone isn't a reliable
    enough scope guard on its own (see module docstring).
    """
    if not hits:
        return 0.0
    floor = _SIMILARITY_FLOOR if _has_domain_signal(query) else _STRICT_SIMILARITY_FLOOR
    if hits[0][1] < floor:
        return 0.0
    return min(1.0, max(0.0, (hits[0][1] - floor) / (1.0 - floor)))


def _build_context_block(hits: list[tuple[dict, float]]) -> str:
    parts = []
    for chunk, score in hits:
        parts.append(
            f"[Source: {chunk['source']}]\nTitle: {chunk['title']}\n{chunk['content']}"
        )
    return "\n\n---\n\n".join(parts)


def _tidy_citations(text: str) -> str:
    """The model sometimes cites as 【Source】; show ordinary brackets instead."""
    text = re.sub(r"(?:【[^】]*】)+",
                  lambda m: " (" + ", ".join(re.findall(r"【([^】]*)】", m.group(0))) + ")",
                  text)
    return re.sub(r"  +\(", " (", text)


def _call_groq(api_key: str, messages: list[dict], model: str) -> Optional[str]:
    try:
        resp = httpx.post(
            _GROQ_URL,
            headers={"Authorization": f"Bearer {api_key}", "Content-Type": "application/json"},
            json={
                "model": model,
                "messages": messages,
                "temperature": 0.2,
                "max_tokens": 800,
                # openai/gpt-oss-* models spend part of the token budget on
                # hidden chain-of-thought before the visible answer; without
                # this they can burn the whole budget and return empty text.
                "reasoning_effort": "low",
            },
            timeout=_GROQ_TIMEOUT_SECONDS,
        )
        if resp.status_code == 200:
            data = resp.json()
            content = data["choices"][0]["message"]["content"].strip()
            return _tidy_citations(content) or None
        logger.warning("Groq call failed (%s): %s", resp.status_code, resp.text[:300])
        return None
    except (httpx.HTTPError, KeyError, ValueError) as exc:
        logger.warning("Groq call error: %s", exc)
        return None


def to_english(message: str, api_key: str) -> Optional[str]:
    """The knowledge base is English, so other messages are translated first."""
    if not api_key:
        return None
    messages = [
        {"role": "system", "content": (
            "Translate the user's Roman Urdu message into one short English "
            "sentence. Output only the translation. Do not answer it.")},
        {"role": "user", "content": message},
    ]
    return (_call_groq(api_key, messages, _GROQ_MODEL_PRIMARY)
            or _call_groq(api_key, messages, _GROQ_MODEL_FALLBACK))


_INTERPRET_PROMPT = (
    "You work out what a user means in a chat with the assistant of IBDMS, a blood "
    "donation app. Allow for any wording, typos, slang and Roman Urdu. Read the "
    "message in the light of the earlier conversation. Never answer the user. "
    "Output exactly one line, one of:\n"
    "YES - accepts what was offered, or just asks to be told more (how, aur batao)\n"
    "NO - declines it\n"
    "ACK - merely acknowledges\n"
    "THANKS - thanks the assistant\n"
    "BYE - is clearly leaving\n"
    "SELF - small talk, or a question about the assistant itself\n"
    "APP: <topic id> - wants to do something in the app or know how it works; "
    "use an id from APP TOPICS\n"
    "ACCOUNT: <id> - asks about their own records; id is one of request_status, "
    "donor_status (can they donate now or when), history, invitations, profile, "
    "trust (their own Trust Factor). Prefer this over HEALTH whenever they ask when "
    "THEY may donate again\n"
    "HEALTH: <their question in English, understandable on its own> - about blood, "
    "donation or health, with words like 'it' or 'the second one' replaced by what "
    "they refer to\n"
    "A term, abbreviation, organisation or law connected with blood (SBTA = Sindh "
    "Blood Transfusion Authority, PBTA, WHO and so on) is HEALTH, even as a single word.\n"
    "UNCLEAR - cannot tell what they mean\n"
    "UNRELATED - nothing to do with blood, health or the app. Questions about "
    "privacy, phone numbers, notifications, location or accounts are APP, not this"
)


def interpret(message: str, history: Optional[list[dict]], api_key: str,
              topics: str = "") -> Optional[str]:
    """One of the labels above, or None when the AI service cannot say."""
    if not api_key:
        return None
    chat = "\n".join(
        f"{'User' if t.get('role') == 'user' else 'Assistant'}: {str(t.get('content', ''))[:400]}"
        for t in (history or [])[-4:]
    )
    messages = [
        {"role": "system", "content": f"{_INTERPRET_PROMPT}\n\nAPP TOPICS:\n{topics}"},
        {"role": "user", "content": f"CONVERSATION:\n{chat or '(none)'}\n\nNEW MESSAGE: {message}"},
    ]
    # The smaller model first: it has its own rate limit, leaving the larger for answers.
    out = (_call_groq(api_key, messages, _GROQ_MODEL_FALLBACK)
           or _call_groq(api_key, messages, _GROQ_MODEL_PRIMARY))
    return out.strip().splitlines()[0].strip() if out else None


def _fallback_from_chunks(hits: list[tuple[dict, float]]) -> str:
    best_chunk, _ = hits[0]
    return (
        f"{best_chunk['content']}\n\n"
        f"_Source: {best_chunk['source']}. (AI generation is temporarily "
        f"unavailable, so this is the raw reference passage.)_"
    )


UNKNOWN_REPLY = (
    "I don't have reliable information to answer that confidently. "
    "I can help with blood fundamentals, blood groups and compatibility, "
    "donation eligibility and procedure, blood-related diseases, "
    "blood-borne infection screening, and blood storage/banking. "
    "For anything else, please check with a qualified healthcare "
    "professional or your local blood bank."
)


def generate_answer(
    query: str,
    hits: list[tuple[dict, float]],
    history: Optional[list[dict]] = None,
    groq_api_key: str = "",
    question: Optional[str] = None,
    name: Optional[str] = None,
    summary: Optional[str] = None,
    language: Optional[str] = None,
) -> dict:
    """
    Generates the final answer from already-retrieved hits (see retrieve()).
    Returns dict: response (str), in_scope (bool), confidence (float 0-1),
    source (str: 'rag_llm' | 'rag_fallback' | 'unknown').
    """
    confidence = confidence_from_hits(query, hits)
    if confidence <= 0.0:
        return {"response": UNKNOWN_REPLY, "in_scope": False, "confidence": 0.0, "source": "unknown"}

    context_block = _build_context_block(hits)

    if not groq_api_key:
        return {
            "response": _fallback_from_chunks(hits),
            "in_scope": True,
            "confidence": confidence,
            "source": "rag_fallback",
        }

    system = _SYSTEM_PROMPT
    if name:
        system += (f"\n\nThe user's first name is {name}. Use it occasionally and "
                   "naturally, not in every reply.")
    if summary:
        system += f"\n\nEarlier in this conversation the user asked: {summary}"
    if language:
        system += (f"\n\nThe user writes in {language}. Reply in {language}, using "
                   "Latin letters, and keep medical terms and numbers exact.")
    messages = [{"role": "system", "content": system}]
    for turn in (history or [])[-6:]:
        role = "user" if turn.get("role") == "user" else "assistant"
        content = str(turn.get("content", ""))[:800]
        if content:
            messages.append({"role": role, "content": content})
    messages.append({
        "role": "user",
        "content": f"CONTEXT:\n{context_block}\n\nQUESTION: {question or query}",
    })

    generated = _call_groq(groq_api_key, messages, _GROQ_MODEL_PRIMARY)
    if generated is None:
        generated = _call_groq(groq_api_key, messages, _GROQ_MODEL_FALLBACK)
    if generated is None:
        return {
            "response": _fallback_from_chunks(hits),
            "in_scope": True,
            "confidence": confidence,
            "source": "rag_fallback",
        }

    return {"response": generated, "in_scope": True, "confidence": confidence, "source": "rag_llm"}

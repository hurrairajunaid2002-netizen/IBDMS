"""
Recognises replies that only make sense with the conversation behind them:
"okay", "yes", "why?", "explain more".
"""

from __future__ import annotations

import re
from typing import Optional

_KINDS = {
    "ack": {
        "ok", "okay", "k", "kk", "alright", "all right", "got it", "ok got it",
        "okay got it", "i see", "fine", "cool", "nice", "good", "hmm", "hm",
        "understood", "i understand", "okay then", "ok then", "acha", "theek hai",
        "theek", "thik hai", "acha theek hai", "sahi hai", "samajh gaya", "samajh gayi",
    },
    "yes": {
        "yes", "yeah", "yep", "yup", "sure", "yes please", "ok yes", "okay yes",
        "please", "go ahead", "continue", "go on", "of course", "haan", "ji",
        "han", "ji haan", "haan ji", "zaroor", "bilkul", "tell me", "yes tell me",
        "show me", "yes show me", "yes help", "yes help me", "ok tell me", "batao", "bataen",
    },
    "no": {
        "no", "nope", "nah", "no thanks", "no thank you", "not now", "nothing",
        "nahi", "nahin", "nai", "ji nahi", "nahi shukriya",
    },
    "bye": {
        "bye", "goodbye", "good bye", "bye bye", "see you", "that s all", "thats all",
        "that is all", "nothing else", "no that s all", "no thats all", "i am done",
        "im done", "done", "allah hafiz", "khuda hafiz", "bas", "bas itna hi",
    },
    "thanks": {
        "thanks", "thank you", "thx", "thank you so much", "thanks a lot",
        "ok thanks", "okay thanks", "ok thank you", "okay thank you", "shukriya",
        "bohat shukriya", "theek hai shukriya", "jazakallah",
    },
    "what": {"what", "wat", "huh", "pardon", "sorry", "kya", "matlab", "what is that"},
    "more": {
        "why", "why so", "why is that", "how", "how so", "how come", "more",
        "explain", "explain more", "explain it", "explain that", "explain this",
        "explain further", "explain in detail", "tell me more", "more details",
        "more detail", "more info", "elaborate", "please elaborate", "in detail",
        "what do you mean", "can you explain", "can you explain more",
        "please explain", "explain please", "explain simply", "simplify",
        "give an example", "example", "for example", "what else", "and",
        "kyun", "kyu", "kaise", "aur batao", "aur bataen", "mazeed batao",
        "mazeed bataen", "samjhao", "samjhaen", "tafseel se batao",
    },
}

# "What causes it?" / "and for women?" lean on the previous question.
_REFERS_BACK = re.compile(
    r"^(and|but|so|also|what about|how about)\b|\b(it|its|that|this|those|these|them|they)\b"
)


def _clean(message: str) -> str:
    return " ".join(re.sub(r"[^a-z0-9+\- ]", " ", message.lower()).split())


_SHORT_FORMS = {"u": "you", "r": "are", "ur": "your", "pls": "please", "plz": "please"}
# Words people stretch when typing: "yess", "okk", "nooo".
_STRETCHABLE = frozenset(
    "yes no ok okay yeah sure thanks bye please nope why what how hi hey hello".split()
)


def normalise(message: str) -> str:
    """Spell out short forms and stretched words; other words are left as typed."""
    def fix(match: re.Match) -> str:
        word = match.group(0)
        low = word.lower()
        if low in _SHORT_FORMS:
            return _SHORT_FORMS[low]
        for shorter in (re.sub(r"(.)\1+$", r"\1", low), re.sub(r"(.)\1{2,}", r"\1", low)):
            if shorter != low and shorter in _STRETCHABLE:
                return shorter
        return word

    # Not next to + or - so that blood groups are never touched.
    return re.sub(r"(?<![\w+\-'])[A-Za-z]+(?![\w+\-'])", fix, message)


_ABOUT_ME = {
    "how_are_you": re.compile(r"^(hi |hello |hey )?how are you( doing)?( today)?$"),
    "who": re.compile(
        r"^(what are you( doing| up to)?|what you doing|who are you|what is your name|"
        r"are you (a |an )?(bot|robot|human|real|ai))( now| today)?$"
    ),
}


def about_assistant(message: str) -> Optional[str]:
    """'how_are_you' or 'who' for a question about the assistant itself."""
    text = _clean(normalise(message))
    return next((kind for kind, p in _ABOUT_ME.items() if p.search(text)), None)


def classify(message: str) -> Optional[str]:
    """'ack', 'yes', 'no', 'more', or None for an ordinary message."""
    text = _clean(normalise(message))
    for kind, phrases in _KINDS.items():
        if text in phrases:
            return kind
    return None


# Words that do not occur in ordinary English questions.
_URDU_WORDS = frozenset(
    "hai hain kya kyun kyu kaise kese kahan kab kitna kitni kitne mujhe mujhay "
    "mera meri mere aap ap apna chahiye chahie batao bataen bataein khoon khon "
    "nahi nahin sakta sakti sakte hoon hun karna karoon karun wala wali liye "
    "theek thik shukriya acha haan zaroor bilkul samjhao mazeed".split()
)
_URDU_SHORT = frozenset(
    "han ji nai bas aur samajh gaya gayi jazakallah allah khuda hafiz sahi".split()
)


def is_roman_urdu(message: str) -> bool:
    words = _clean(message).split()
    hits = sum(word in _URDU_WORDS for word in words)
    if len(words) <= 3 and classify(message):
        return hits > 0 or any(word in _URDU_SHORT for word in words)
    return hits >= 2


_OFFER = re.compile(
    r"would you like|do you want|shall i|should i|i can (also )?(explain|tell|share|walk)|"
    r"if you(['’]d| would)? like|let me know if", re.IGNORECASE
)


def offer_in(reply: str) -> Optional[str]:
    """The next step a reply offered, if it ended by offering one."""
    sentences = re.split(r"(?<=[.?!])\s+", reply.strip())
    for sentence in reversed(sentences[-2:]):
        if _OFFER.search(sentence):
            return sentence[:300]
    return None


def refers_back(message: str) -> bool:
    text = _clean(message)
    return len(text.split()) <= 8 and bool(_REFERS_BACK.search(text))

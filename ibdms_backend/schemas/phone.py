"""Pakistani mobile numbers: 11 digits starting 03."""
import re

PHONE_ERROR = "Enter a valid Pakistani mobile number: 11 digits starting with 03."
_MOBILE = re.compile(r"03[0-9]{9}")


def require_mobile(value: str) -> str:
    """The number as typed, or ValueError. Used wherever a number is entered."""
    value = (value or "").strip()
    if not _MOBILE.fullmatch(value):
        raise ValueError(PHONE_ERROR)
    return value


def has_valid_mobile(stored: str) -> bool:
    """For numbers already saved, where +92 3.. means the same as 03.."""
    digits = re.sub(r"[\s\-()]", "", stored or "")
    return bool(_MOBILE.fullmatch(re.sub(r"^\+92", "0", digits)))

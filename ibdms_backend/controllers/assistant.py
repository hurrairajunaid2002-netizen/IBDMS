"""
IBDMS Project Assistant
=======================
Answers users' questions about THIS project only:

  1. Personal answers   — "where is my request?", "when can I donate again?"
                          (only when the caller is logged in; read from the DB)
  2. Project knowledge  — how to use the app / website, how matching, consent,
                          privacy, notifications, history and the admin panel work
  3. Health knowledge   — blood-donation eligibility FAQ (chatbot_controller.py)

Anything else is politely declined. Retrieval is phrase-based (no external
API or model), so it is instant, free and never invents features: every answer
below describes behaviour that exists in the code base.
"""

from __future__ import annotations

import re
from datetime import datetime
from typing import Optional

from sqlalchemy.orm import Session

from controllers import chatbot_controller as health
from controllers.blood_compatibility import compatible_donor_groups, normalize_blood_group

DEFAULT_SUGGESTIONS = [
    "How do I request blood?",
    "How does donor matching work?",
    "How do I become a donor?",
    "Is my contact number private?",
]

OUT_OF_SCOPE_REPLY = (
    "I can only help with the **IBDMS blood donation system** — requesting blood, "
    "becoming a donor, how matching and privacy work, your account, alerts and "
    "history, and blood-donation eligibility.\n\n"
    "Try asking one of the questions below."
)


# ── Project knowledge base ───────────────────────────────────────────────────
# (topic id, trigger phrases, answer, follow-up suggestions)

_PROJECT_KB: list[dict] = [
    {
        "id": "about",
        "phrases": ["what is ibdms", "about ibdms", "about this app", "about this project",
                    "what is this app", "what is this website", "what does this app do",
                    "what does ibdms do", "purpose of this", "what is this system", "ibdms"],
        "answer": (
            "**IBDMS — Intelligent Blood Donation Management System**\n\n"
            "It connects people who urgently need blood with compatible donors nearby.\n\n"
            "• A recipient posts a request (blood group, units, urgency, location).\n"
            "• The system finds medically compatible donors by real distance, "
            "starting at 5 km and widening up to 50 km.\n"
            "• Donors are invited and **choose to accept or decline**.\n"
            "• Contact details are shared only after a donor accepts.\n\n"
            "The mobile app and the website use the same account and the same data."
        ),
        "suggestions": ["How do I request blood?", "How do I become a donor?", "Is my contact number private?"],
    },
    {
        "id": "signup",
        "phrases": ["sign up", "signup", "register", "create account", "create an account",
                    "new account", "join", "how to start", "get started", "google sign in",
                    "sign in with google", "login with google"],
        "answer": (
            "**Creating an account**\n\n"
            "1. Open the app or website and choose **Sign Up**.\n"
            "2. Enter your name, email, phone number, blood group and a password — "
            "or continue with **Google**.\n"
            "3. After signing in, choose how you want to use IBDMS: **Donor** or **Recipient**. "
            "You can switch later, and you can do both.\n\n"
            "Your blood group and phone number are required so we can match you correctly."
        ),
        "suggestions": ["What is the difference between donor and recipient?", "I forgot my password", "How do I become a donor?"],
    },
    {
        "id": "login_problem",
        "phrases": ["cannot login", "can't login", "cant login", "unable to login", "login problem",
                    "login failed", "login not working", "can't log in", "cannot log in",
                    "wrong password", "invalid credentials", "unable to sign in", "can't sign in"],
        "answer": (
            "**Trouble signing in?**\n\n"
            "• Check the email and password for typos (passwords are case-sensitive).\n"
            "• Signed up with Google? Use **Sign in with Google** instead of a password.\n"
            "• Forgot your password? Use **Forgot Password** — we email a 6-digit code "
            "that is valid for 15 minutes.\n"
            "• Make sure you have an internet connection and the app is up to date.\n\n"
            "Administrators sign in through the separate admin gateway."
        ),
        "suggestions": ["I forgot my password", "How do I sign up?"],
    },
    {
        "id": "forgot_password",
        "phrases": ["forgot password", "forgot my password", "reset password", "reset my password",
                    "change password", "lost password", "otp", "verification code", "reset code"],
        "answer": (
            "**Resetting your password**\n\n"
            "1. On the login screen tap **Forgot Password**.\n"
            "2. Enter your account email — we send a **6-digit code** (valid for 15 minutes). "
            "Check your spam folder if it does not arrive.\n"
            "3. Enter the code and choose a new password.\n\n"
            "Accounts created with Google do not have a password; just use Google sign-in."
        ),
        "suggestions": ["I cannot log in", "How do I sign up?"],
    },
    {
        "id": "roles",
        "phrases": ["donor and recipient", "difference between donor", "recipient mode", "donor mode",
                    "switch mode", "switch role", "change role", "my role", "both donor",
                    "role", "roles", "request and donate", "can i donate and request", "dual role"],
        "answer": (
            "**Donor vs Recipient**\n\n"
            "• **Recipient** — you need blood. You post a request on the **Emergency** tab.\n"
            "• **Donor** — you volunteer to give blood. You receive invitations on the **Alerts** tab.\n\n"
            "Every user can do both. Use the **Request / Donate** switch at the top of the app "
            "to change mode. You are never matched with your own request."
        ),
        "suggestions": ["How do I request blood?", "How do I become a donor?"],
    },
    {
        "id": "request_blood",
        "phrases": ["request blood", "need blood", "ask for blood", "emergency request", "post a request",
                    "create request", "create a request", "make a request", "find a donor", "find donor",
                    "search for donor", "search donors", "how to request", "blood urgently", "i need a donor",
                    "emergency tab", "emergency screen"],
        "answer": (
            "**Requesting blood**\n\n"
            "1. Open the **Emergency** tab.\n"
            "2. Allow location access (your GPS position is the centre of the search).\n"
            "3. Choose the **blood group needed**, the **units** and the **urgency**, "
            "then start the search.\n"
            "4. Watch the live map: the search starts at **5 km** and widens by 5 km "
            "every 2 minutes, up to **50 km**.\n"
            "5. When a donor accepts, their contact details appear and you can call or message them.\n\n"
            "You can cancel the search at any time. For a life-threatening emergency also "
            "contact a hospital or your local emergency number directly."
        ),
        "suggestions": ["How does donor matching work?", "No donors were found", "How do I cancel a request?"],
    },
    {
        "id": "matching",
        "phrases": ["how does matching work", "how matching works", "matching work", "how are donors found",
                    "how do you find donors", "how donors are matched", "matching algorithm", "how it works",
                    "how does it work", "how does the search work", "haversine", "compatible donors",
                    "who gets matched", "who can be matched", "donor matching"],
        "answer": (
            "**How donor matching works**\n\n"
            "1. **Blood compatibility** — only donors whose blood group can safely be given to "
            "the patient are considered (for example an A+ patient can receive A+, A-, O+, O-).\n"
            "2. **Distance** — real straight-line distance from the request location, "
            "starting within **5 km** and growing by 5 km every 2 minutes up to **50 km**.\n"
            "3. **Availability** — donors must be **Active**, and not within their "
            "**60-day rest** after a donation. You are never matched with yourself.\n"
            "4. **Consent** — each matching donor is invited and has **5 minutes** to accept or decline."
        ),
        "suggestions": ["What is the search radius?", "Is my contact number private?", "What is the 60 day rule?"],
    },
    {
        "id": "radius",
        "phrases": ["search radius", "radius", "how far", "how many km", "50 km", "5 km", "expand",
                    "expansion", "widen", "how wide", "distance limit", "maximum distance"],
        "answer": (
            "**Search radius**\n\n"
            "The search begins at **5 km**. If not enough donors accept, it automatically "
            "widens by **5 km every 2 minutes** (5 → 10 → 15 … up to **50 km**). "
            "If nobody has accepted at 50 km the request ends as *Unfulfilled*.\n\n"
            "The countdown on the Emergency screen shows when the next expansion happens."
        ),
        "suggestions": ["No donors were found", "How does donor matching work?"],
    },
    {
        "id": "no_donors",
        "phrases": ["no donors", "no donor found", "nobody accepted", "no one accepted", "no match",
                    "not finding donors", "donors not found", "no response", "nobody responded",
                    "why no donor", "can't find donor", "cannot find donor", "still searching",
                    "no donors in range"],
        "answer": (
            "**No donors yet?**\n\n"
            "• Be patient for a few minutes — the radius keeps widening automatically up to 50 km.\n"
            "• Check that **location is on** and accurate; the search is centred on your GPS position.\n"
            "• Rare blood groups naturally have fewer compatible donors.\n"
            "• Donors are only found if they are **Active** and have location enabled.\n"
            "• If the request ends *Unfulfilled*, you can start a new one.\n\n"
            "For urgent needs, contact a hospital or blood bank in parallel."
        ),
        "suggestions": ["What is the search radius?", "How do I request blood?"],
    },
    {
        "id": "consent_privacy",
        "phrases": ["privacy", "private", "contact number", "phone number", "who can see my",
                    "personal information", "personal data", "is my data safe", "data safe",
                    "contact details", "when are contact", "contact unlock", "unlock", "share my number",
                    "is my number", "consent", "alias"],
        "answer": (
            "**Privacy and consent**\n\n"
            "• Before anyone accepts, recipients only see a **short alias** (like *Ahmed K.*), "
            "the blood group and the distance — never a phone number or exact location.\n"
            "• A donor's contact details are shared **only after that donor taps Accept**.\n"
            "• At that moment the donor also receives the recipient's contact details and the "
            "pickup location.\n"
            "• Declining costs you nothing and you will not be asked again for that request."
        ),
        "suggestions": ["How do I accept a request?", "How long do I have to respond?"],
    },
    {
        "id": "respond_invitation",
        "phrases": ["accept a request", "accept request", "decline", "reject request", "how do i accept",
                    "respond to request", "respond to a request", "invitation", "invited", "how long do i have",
                    "5 minutes", "time to respond", "expired", "expire", "countdown", "alerts tab",
                    "donation request", "someone needs my blood"],
        "answer": (
            "**Responding to a request (donors)**\n\n"
            "When your blood group fits a nearby request you get a notification and a pop-up "
            "with **Accept** and **Decline**. You can also find it on the **Alerts** tab.\n\n"
            "• You have **5 minutes** to answer; a countdown is shown. After that the "
            "invitation expires.\n"
            "• **Accept** — you instantly receive the recipient's contact details, a Call/Message "
            "button and directions to the patient.\n"
            "• **Decline** — the request is dismissed and you won't be asked again for it.\n"
            "• If enough donors have already accepted, the request closes and further invitations expire."
        ),
        "suggestions": ["Is my contact number private?", "What is the 60 day rule?", "How do I become a donor?"],
    },
    {
        "id": "become_donor",
        "phrases": ["become a donor", "become donor", "enrol", "enroll", "volunteer", "register as donor",
                    "sign up as donor", "want to donate", "want to be a donor", "how to donate",
                    "how do i donate", "donor profile", "donor registration", "start donating"],
        "answer": (
            "**Becoming a donor**\n\n"
            "1. Open the **Alerts** tab (Donate mode).\n"
            "2. If you are not enrolled yet you will see a **Become a Volunteer Donor** banner — tap it.\n"
            "3. Confirm your blood group, weight and date of birth and allow location access.\n"
            "4. Turn **Availability** to *Active* so you can be matched.\n\n"
            "Keep the app's location permission on so nearby recipients can find you. "
            "You can switch yourself to Inactive any time."
        ),
        "suggestions": ["Am I eligible to donate?", "What does Active / Inactive mean?", "What is the 60 day rule?"],
    },
    {
        "id": "availability",
        "phrases": ["availability", "available", "active inactive", "inactive", "go offline", "stop receiving",
                    "stop getting requests", "turn off alerts", "not receiving requests", "no requests coming",
                    "why am i not getting", "locked", "lock"],
        "answer": (
            "**Availability**\n\n"
            "• **Active** — you can be matched and invited.\n"
            "• **Inactive** — you are hidden from searches. Toggle it on the **Alerts** tab.\n"
            "• **Locked** — set by an administrator; you cannot be matched until it is lifted.\n\n"
            "Not receiving requests? Make sure you are Active, location permission is on, "
            "you are not in your 60-day rest, and notifications are allowed."
        ),
        "suggestions": ["What is the 60 day rule?", "How do notifications work?"],
    },
    {
        "id": "cooldown",
        "phrases": ["60 day", "60 days", "60-day", "sixty day", "rest period", "cooldown period",
                    "waiting period", "donate again", "next donation", "how soon can i donate",
                    "deferral", "recently donated", "after i donate"],
        "answer": (
            "**The 60-day rest rule**\n\n"
            "After a completed donation you are automatically excluded from matching for "
            "**60 days** so your body can recover (medical guidance is at least 56 days "
            "between whole-blood donations). After that you are matched again automatically.\n\n"
            "Ask me **\"when can I donate again?\"** to see your own date."
        ),
        "suggestions": ["When can I donate again?", "Am I eligible to donate?"],
    },
    {
        "id": "history",
        "phrases": ["history", "my donations", "past donations", "donation history", "previous requests",
                    "past requests", "received blood", "how many times", "my records", "my activity"],
        "answer": (
            "**My History**\n\n"
            "Open **Profile → My History**. It has three tabs:\n"
            "• **Donated** — blood you have given.\n"
            "• **Received** — blood you have received and from whom.\n"
            "• **Requests** — every request you made and its status.\n\n"
            "It is the same on the app and the website."
        ),
        "suggestions": ["What do the request statuses mean?", "When can I donate again?"],
    },
    {
        "id": "cancel_request",
        "phrases": ["cancel request", "cancel a request", "cancel my request", "cancel search",
                    "stop search", "stop the search", "withdraw request", "delete request", "wrong request"],
        "answer": (
            "**Cancelling a request**\n\n"
            "On the **Emergency** screen tap **Cancel** while the search is running. "
            "The request is closed, open invitations stop, and you can start a new one at any time."
        ),
        "suggestions": ["How do I request blood?", "What do the request statuses mean?"],
    },
    {
        "id": "statuses",
        "phrases": ["status", "statuses", "pending", "fulfilled", "unfulfilled", "what does pending",
                    "what does fulfilled", "request status", "match status", "awaiting reply",
                    "what does accepted mean"],
        "answer": (
            "**Request statuses**\n\n"
            "• **Pending** — searching for donors.\n"
            "• **Fulfilled** — enough donors accepted for the units you need.\n"
            "• **Cancelled** — you cancelled it.\n"
            "• **Unfulfilled** — nobody accepted by the 50 km limit.\n"
            "• **Expired** — closed automatically.\n\n"
            "**Donor invitation statuses:** *Awaiting reply* (invited, not answered yet), "
            "*Accepted*, *Declined*, *Expired* (no answer in 5 minutes), *Completed*."
        ),
        "suggestions": ["How does donor matching work?", "Show my request status"],
    },
    {
        "id": "location",
        "phrases": ["location", "gps", "location permission", "allow location", "enable location",
                    "location not working", "wrong location", "my position", "map not loading",
                    "location access", "turn on location"],
        "answer": (
            "**Location**\n\n"
            "IBDMS needs your GPS position to find the closest compatible donors "
            "(recipients) or to know which requests are near you (donors).\n\n"
            "• Allow **location access** when asked, and keep device location **on**.\n"
            "• If it is wrong: use the **My Location** button on the map, or move outdoors.\n"
            "• On the website, allow location in the browser's address-bar permission pop-up.\n"
            "• Donors' positions refresh automatically while the Alerts screen is open.\n\n"
            "Exact coordinates are never shown to other users before consent."
        ),
        "suggestions": ["Is my contact number private?", "No donors were found"],
    },
    {
        "id": "distance",
        "phrases": ["distance", "how far is", "m away", "km away", "meters away", "metres away",
                    "distance shown", "distance mean", "kilometres", "kilometers"],
        "answer": (
            "**Distance**\n\n"
            "Distances are straight-line (as the crow flies) from the request location, "
            "shown like Google Maps — metres below 1 km (e.g. *350 m away*), then kilometres "
            "(*1.2 km*, *12 km*). Road distance can be longer; use the **Directions** button for the route."
        ),
        "suggestions": ["What is the search radius?", "How do I request blood?"],
    },
    {
        "id": "notifications",
        "phrases": ["notification", "notifications", "push notification", "alerts not coming",
                    "not getting notifications", "email alert", "sms", "how will i know",
                    "how do i get notified", "notify", "sound", "vibrate"],
        "answer": (
            "**Notifications**\n\n"
            "You are alerted in three ways:\n"
            "• **Push notification** on your phone (allow notifications for the app).\n"
            "• **Live in-app alert** with a sound/vibration while the app is open.\n"
            "• **Email** for important events such as an accepted request.\n\n"
            "If you miss alerts: allow notifications in your phone settings, keep the app "
            "logged in, and stay **Active**."
        ),
        "suggestions": ["Why am I not getting requests?", "How do I accept a request?"],
    },
    {
        "id": "units_urgency",
        "phrases": ["units", "how many units", "urgency", "critical", "urgent level", "low medium critical",
                    "number of units", "how much blood"],
        "answer": (
            "**Units and urgency**\n\n"
            "• **Units** — how many donors/units you need. The request is *Fulfilled* once that "
            "many donors have accepted.\n"
            "• **Urgency** (Low, Medium, Critical) is shown to donors so they understand how "
            "pressing the need is. Choose it honestly — misuse reduces trust.\n\n"
            "One unit is roughly 450 mL of whole blood."
        ),
        "suggestions": ["How do I request blood?", "What do the request statuses mean?"],
    },
    {
        "id": "compatibility",
        "phrases": ["blood group compatibility", "which blood group", "compatible blood", "who can donate to",
                    "who can i donate to", "who can i receive", "which donors", "universal donor",
                    "universal recipient", "compatibility chart"],
        "answer": (
            "**Blood compatibility used by IBDMS**\n\n"
            "• O- can give to everyone (universal donor).\n"
            "• AB+ can receive from everyone (universal recipient).\n"
            "• A+ receives from A+, A-, O+, O-.   • A- receives from A-, O-.\n"
            "• B+ receives from B+, B-, O+, O-.   • B- receives from B-, O-.\n"
            "• AB- receives from A-, B-, AB-, O-.   • O+ receives from O+, O-.   • O- receives only from O-.\n\n"
            "Tell me a blood group (for example *\"who can donate to B+\"*) and I will list the exact donors."
        ),
        "suggestions": ["Am I eligible to donate?", "How does donor matching work?"],
    },
    {
        "id": "website_app",
        "phrases": ["website", "web version", "mobile app", "android", "iphone", "ios", "same account",
                    "app and website", "install the app", "download the app", "browser", "different devices"],
        "answer": (
            "**App and website**\n\n"
            "IBDMS is available as a **mobile app** and as a **website**. Both use the same "
            "account, the same requests, history and alerts — sign in anywhere with the same "
            "email and password (or Google)."
        ),
        "suggestions": ["How do I sign up?", "How do notifications work?"],
    },
    {
        "id": "chatbot",
        "phrases": ["chatbot", "chat bot", "assistant", "what can you do", "what can you help",
                    "help me", "help", "how can you help", "your features", "eligibility check",
                    "eligibility test"],
        "answer": (
            "**I can help you with**\n\n"
            "• Using IBDMS — signing up, requesting blood, becoming a donor, alerts, history.\n"
            "• How matching, the search radius, consent and privacy work.\n"
            "• Your own situation, once you are logged in: *\"Show my request status\"*, "
            "*\"When can I donate again?\"*, *\"My donation history\"*.\n"
            "• Blood-donation eligibility and health guidelines.\n\n"
            "For a guided step-by-step check, open the **Chatbot** tab and tap "
            "**Start Eligibility Check**."
        ),
        "suggestions": ["Show my request status", "When can I donate again?", "How do I request blood?"],
    },
    {
        "id": "admin",
        "phrases": ["admin", "administrator", "admin panel", "admin dashboard", "admin login",
                    "dashboard", "manage users", "analytics", "heatmap", "blood stock"],
        "answer": (
            "**Administrator panel**\n\n"
            "Administrators sign in through the admin gateway. The dashboard shows blood stock "
            "by group, request trends, a donor heatmap and lists of donors, users and requests, "
            "and lets admins correct profiles or resolve stuck requests.\n\n"
            "Normal users cannot access it. Admin accounts are created by the system owner."
        ),
        "suggestions": ["How do I sign up?", "What is IBDMS?"],
    },
    {
        "id": "self_request",
        "phrases": ["my own request", "see my own request", "why can't i see my request",
                    "own request", "request for myself", "can i donate to myself", "self request"],
        "answer": (
            "**Your own requests**\n\n"
            "You are never matched with your own request, so you will not get an invitation "
            "for blood you asked for. If a family member needs blood, post the request from your "
            "account using **their** blood group; compatible donors will still be found."
        ),
        "suggestions": ["How do I request blood?", "How does donor matching work?"],
    },
    {
        "id": "emergency",
        "phrases": ["life threatening", "dying", "ambulance", "hospital", "blood bank",
                    "emergency number", "critical patient", "accident", "urgent help"],
        "answer": (
            "**In a life-threatening emergency**\n\n"
            "Call your local emergency number or go straight to the nearest hospital. "
            "IBDMS helps you reach volunteer donors faster, but it does not replace "
            "emergency medical services or a hospital blood bank. You can run an IBDMS "
            "request at the same time."
        ),
        "suggestions": ["How do I request blood?", "No donors were found"],
    },
    {
        "id": "thanks",
        "phrases": ["thanks", "thank you", "thx", "great", "awesome", "perfect", "ok thanks"],
        "answer": "You're welcome! 🩸 Every donation can save lives. Ask me anything else about IBDMS.",
        "suggestions": DEFAULT_SUGGESTIONS,
    },
    {
        "id": "hello",
        "phrases": ["hello", "hi", "hey", "good morning", "good evening", "assalam", "salam", "salaam"],
        "answer": (
            "Hello! 👋 I'm the **IBDMS assistant**. I can help you request blood, become a "
            "donor, understand matching and privacy, or check your own request and donation status.\n\n"
            "What would you like to know?"
        ),
        "suggestions": DEFAULT_SUGGESTIONS,
    },
]

# Topics whose phrases are generic words must not outrank a clear intent.
_GENERIC_TOPICS = {"thanks", "hello", "chatbot", "about", "status"}


def _normalize(text: str) -> str:
    return " " + re.sub(r"[^a-z0-9+\- ]", " ", text.lower()).strip() + " "


def _tokens(text: str) -> list[str]:
    return re.sub(r"[^a-z0-9 ]", " ", text.lower()).split()


def _score_project(query_norm: str) -> tuple[Optional[dict], float]:
    """Phrase scoring: longer matched phrases are worth more."""
    best: Optional[dict] = None
    best_score = 0.0
    for topic in _PROJECT_KB:
        score = 0.0
        for phrase in topic["phrases"]:
            p = " " + phrase.lower() + " "
            if p in query_norm:
                words = len(phrase.split())
                score += 1.0 + 1.0 * (words - 1)
        if topic["id"] in _GENERIC_TOPICS:
            score *= 0.6
        if score > best_score:
            best, best_score = topic, score
    return best, best_score


# ── Personal (account-aware) answers ────────────────────────────────────────

_PERSONAL_PATTERNS = {
    "request_status": re.compile(
        r"(my (blood )?request|request status\b|status of (my )?request|where is my request|"
        r"any donor (found|accepted)|did (anyone|any donor|someone) accept|has anyone accepted|"
        r"how is my request|my search)"),
    "donor_status": re.compile(
        r"(when can i (donate|give blood) again|can i donate (now|today)|am i eligible( now| today)?$|"
        r"my cooldown|my rest period|my last donation|my availability|am i (active|available|locked)|"
        r"am i in cooldown|next time i can donate)"),
    "history": re.compile(
        r"(my (donation )?history|my donations|how many (times|units|donations).*(i|my)|"
        r"how many times (have )?i|have i donated|did i donate|blood i (have )?received|my past)"),
    "invitations": re.compile(
        r"(my (pending )?(invitations?|invites?)|any (request|invitation)s? (for me|near me)|"
        r"requests? (waiting|pending) for me|do i have (any )?(request|invitation|alert))"),
    "profile": re.compile(
        r"(my (profile|account|blood group|blood type|role)|who am i|which role am i|what is my role)"),
}


_HOWTO = re.compile(r"\b(how (do|can|to|would|should)|what (do|does|is the meaning)|meaning|mean|where (do|can))\b")


def _detect_personal(query: str) -> Optional[str]:
    q = " ".join(_tokens(query))
    howto = bool(_HOWTO.search(q))
    for intent, pattern in _PERSONAL_PATTERNS.items():
        if pattern.search(q):
            # "How do I see my history?" is a help question, not an account lookup.
            if howto and intent in ("history", "request_status", "profile", "invitations"):
                continue
            return intent
    return None


def _login_required() -> dict:
    return _result(
        "Please **log in** first so I can look up your own details. "
        "Once you are signed in I can show your request status, donation history and eligibility.",
        True, 1.0, ["How do I sign up?", "How do I request blood?"], "personal",
    )


def _personal_answer(intent: str, db: Session, user_id: int) -> dict:
    from models.donor import DonorProfile
    from models.history import DonorDonationHistory, RecipientReceiptHistory
    from models.match import DonorMatchResponse
    from models.recipient import RecipientProfile
    from models.request import BloodRequest
    from models.user import User
    from controllers.matching_engine import get_donor_cooldown

    user = db.query(User).filter(User.user_id == user_id).first()
    first = (user.full_name.split()[0] if user and user.full_name else "there")

    if intent == "profile":
        return _result(
            f"**Your profile**\n\n• Name: {user.full_name if user else '—'}\n"
            f"• Blood group: {(user.blood_group if user else None) or 'not set'}\n"
            f"• Current role: {user.role if user else '—'}\n\n"
            "You can act as both donor and recipient using the Request / Donate switch.",
            True, 1.0, ["When can I donate again?", "Show my request status"], "personal")

    if intent == "request_status":
        req = (
            db.query(BloodRequest)
            .join(RecipientProfile, BloodRequest.recipient_id == RecipientProfile.recipient_id)
            .filter(RecipientProfile.user_id == user_id)
            .order_by(BloodRequest.created_at.desc())
            .first()
        )
        if not req:
            return _result(
                f"{first}, you have not made a blood request yet. Open the **Emergency** tab to start one.",
                True, 1.0, ["How do I request blood?"], "personal")
        rows = db.query(DonorMatchResponse.status).filter(
            DonorMatchResponse.request_id == req.request_id).all()
        counts: dict[str, int] = {}
        for (st,) in rows:
            counts[st] = counts.get(st, 0) + 1
        waiting = counts.get("FOUND", 0)
        accepted = counts.get("ACCEPTED", 0) + counts.get("COMPLETED", 0)
        lines = [
            f"**Your latest request (#{req.request_id})**\n",
            f"• Blood group: {req.blood_group_needed} · {req.units_required} unit(s) · {req.urgency_level}",
            f"• Status: **{req.status}**",
        ]
        if req.status == "Pending":
            lines.append(f"• Searching within **{int(req.current_radius_km or 5)} km** (widens by 5 km every 2 min, max 50 km)")
        lines.append(f"• Donors who accepted: **{accepted}** of {req.units_required} needed")
        if waiting:
            lines.append(f"• Donors invited and still deciding: {waiting}")
        if req.status == "Fulfilled":
            lines.append("\nGreat news — enough donors accepted. Their contact details are on the Emergency screen.")
        elif req.status == "Unfulfilled":
            lines.append("\nNobody accepted within 50 km. You can start a new request.")
        return _result("\n".join(lines), True, 1.0,
                       ["What do the request statuses mean?", "How do I cancel a request?"], "personal")

    if intent == "donor_status":
        donor = db.query(DonorProfile).filter(DonorProfile.user_id == user_id).first()
        if not donor:
            return _result(
                "You are not enrolled as a donor yet. Open the **Alerts** tab and tap "
                "**Become a Volunteer Donor** to join.",
                True, 1.0, ["How do I become a donor?"], "personal")
        cd = get_donor_cooldown(donor)
        if cd["is_in_cooldown"]:
            msg = (f"You donated on {cd['last_donation_date']}. You are resting for "
                   f"**{cd['days_remaining']} more day(s)** and can donate again from "
                   f"**{cd['eligible_date']}**.")
        elif donor.last_donation_date:
            msg = (f"Your last donation was on {donor.last_donation_date.isoformat()}. "
                   "Your 60-day rest is over — you can donate now.")
        else:
            msg = "You have no recorded donation yet, so no rest period applies — you can donate now."
        msg += (f"\n\n• Availability: **{donor.availability_status}**"
                f"\n• Total donations: **{int(donor.lifetime_donations or 0)}**")
        if donor.availability_status != "Active":
            msg += "\n\nTurn Availability to *Active* on the Alerts tab to receive requests."
        return _result(msg, True, 1.0, ["What is the 60 day rule?", "Am I eligible to donate?"], "personal")

    if intent == "history":
        donor = db.query(DonorProfile).filter(DonorProfile.user_id == user_id).first()
        donated = 0
        if donor:
            donated = sum(u for (u,) in db.query(DonorDonationHistory.units)
                          .filter(DonorDonationHistory.donor_id == donor.donor_id).all())
        recipient = db.query(RecipientProfile).filter(RecipientProfile.user_id == user_id).first()
        received = requests = 0
        if recipient:
            received = sum(u for (u,) in db.query(RecipientReceiptHistory.units)
                           .filter(RecipientReceiptHistory.recipient_id == recipient.recipient_id).all())
            requests = db.query(BloodRequest).filter(
                BloodRequest.recipient_id == recipient.recipient_id).count()
        return _result(
            f"**Your activity**\n\n• Units donated: **{donated}**\n• Units received: **{received}**\n"
            f"• Requests made: **{requests}**\n\nOpen **Profile → My History** for the full list.",
            True, 1.0, ["How do I see my history?", "When can I donate again?"], "personal")

    if intent == "invitations":
        now = datetime.utcnow()
        pending = (
            db.query(DonorMatchResponse)
            .filter(DonorMatchResponse.donor_user_id == user_id,
                    DonorMatchResponse.status == "FOUND",
                    DonorMatchResponse.expires_at > now)
            .count()
        )
        if pending:
            return _result(
                f"You have **{pending} request(s)** waiting for your answer. "
                "Open the **Alerts** tab to accept or decline before the timer runs out.",
                True, 1.0, ["How long do I have to respond?"], "personal")
        return _result(
            "No open invitations right now. You will be notified as soon as a compatible "
            "request appears nearby — make sure you are **Active**.",
            True, 1.0, ["Why am I not getting requests?"], "personal")

    return _result(OUT_OF_SCOPE_REPLY, False, 0.0, DEFAULT_SUGGESTIONS, "fallback")


# ── Dynamic compatibility lookups ───────────────────────────────────────────

_BG_RE = re.compile(r"\b(ab|a|b|o)\s*(\+|-|positive|negative|pos|neg)", re.IGNORECASE)


def _extract_blood_group(query: str) -> Optional[str]:
    m = _BG_RE.search(query.replace("−", "-"))
    if not m:
        return None
    sign = m.group(2).lower()
    rh = "+" if sign in ("+", "positive", "pos") else "-"
    return normalize_blood_group(f"{m.group(1)}{rh}")


def _compat_answer(query: str) -> Optional[dict]:
    q = query.lower()
    bg = _extract_blood_group(query)
    if not bg:
        return None
    if re.search(r"(who can (donate|give) (blood )?to|donors? for|receive from|can receive|get blood from|compatible (with|donors))", q):
        donors = ", ".join(compatible_donor_groups(bg))
        return _result(
            f"A **{bg}** patient can receive blood from: **{donors}**.\n\n"
            "IBDMS only invites donors from these groups.",
            True, 1.0, ["How does donor matching work?", "How do I request blood?"], "project")
    if re.search(r"(who can i (donate|give)|i am|i'm|my blood|can .* donate to)", q):
        recipients = [g for g in ("A+", "A-", "B+", "B-", "AB+", "AB-", "O+", "O-")
                      if bg in compatible_donor_groups(g)]
        return _result(
            f"**{bg}** donors can give blood to: **{', '.join(recipients)}**.",
            True, 1.0, ["Am I eligible to donate?", "How do I become a donor?"], "project")
    return None


# ── Health knowledge retrieval ──────────────────────────────────────────────
# Generic phrases that appear in many questions carry little signal on their own.
_WEAK_HEALTH_PHRASES = {
    "can i donate", "am i eligible", "eligible", "eligibility", "requirements", "conditions",
    "criteria", "qualify", "check eligibility", "how", "again", "give", "receive", "type",
    "rest", "light", "old", "country", "needle", "wait", "process", "steps", "good for",
    "needed", "years", "female", "period", "ink",
}
_SKIP_HEALTH_TOPICS = {24}  # greeting topic — handled by the project KB


def _retrieve_health(query_norm: str) -> tuple[str, float]:
    best_resp, best = "", 0.0
    for idx, (keywords, response) in enumerate(health._TOPICS):
        if idx in _SKIP_HEALTH_TOPICS:
            continue
        score = 0.0
        for phrase in keywords:
            if (" " + phrase.lower() + " ") in query_norm:
                if phrase.lower() in _WEAK_HEALTH_PHRASES:
                    # Multi-word generics ("can i donate") still signal intent; single words do not.
                    score += 0.8 if " " in phrase else 0.4
                else:
                    score += 1.0 + 0.8 * (len(phrase.split()) - 1)
        if score > best:
            best_resp, best = response, score
    return best_resp, best


# ── Public API ───────────────────────────────────────────────────────────────

def _result(response: str, in_scope: bool, confidence: float,
            suggestions: list[str], source: str) -> dict:
    return {
        "response": response,
        "in_scope": in_scope,
        "confidence": round(float(confidence), 4),
        "suggestions": suggestions,
        "source": source,
    }


def answer(query: str, db: Optional[Session] = None, user_id: Optional[int] = None) -> dict:
    """Main entry point used by the chatbot routes."""
    query = (query or "").strip()
    if not query:
        return _result("Please type a question and I'll help.", True, 0.0, DEFAULT_SUGGESTIONS, "fallback")
    if len(query) > 500:
        query = query[:500]

    # 1 — Personal, account-aware answers.
    intent = _detect_personal(query)
    if intent:
        if db is None or user_id is None:
            return _login_required()
        return _personal_answer(intent, db, user_id)

    # 2 — Dynamic blood-group compatibility.
    compat = _compat_answer(query)
    if compat:
        return compat

    # 3 — Project knowledge vs health knowledge.
    qn = _normalize(query)
    topic, p_score = _score_project(qn)
    h_response, h_score = _retrieve_health(qn)

    if topic and (p_score >= 2.0 or (p_score >= 1.0 and h_score < 1.0)):
        return _result(topic["answer"], True, min(1.0, p_score / 3), topic["suggestions"], "project")
    if h_response and h_score >= 0.8:
        return _result(h_response, True, min(1.0, h_score / 2),
                       ["Am I eligible to donate?", "How do I become a donor?", "What is the 60 day rule?"],
                       "health")
    if topic:
        return _result(topic["answer"], True, min(1.0, p_score / 3), topic["suggestions"], "project")

    return _result(OUT_OF_SCOPE_REPLY, False, 0.0, DEFAULT_SUGGESTIONS, "fallback")

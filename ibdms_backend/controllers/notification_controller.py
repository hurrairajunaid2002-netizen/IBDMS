"""
Multi-Channel Notification Controller
======================================
Handles all outbound communications for IBDMS:

  SMTP Email  — Login security alerts, forgot-password OTPs,
                blood-request donor notifications.
  FCM Push    — Real-time push alerts to matched donors when a
                blood request is created or escalated.

Configuration (set in .env):
  SMTP_HOST         e.g. smtp.gmail.com
  SMTP_PORT         587 (TLS) or 465 (SSL)
  SMTP_USER         your-email@gmail.com
  SMTP_PASSWORD     Gmail App Password (not account password)
  SMTP_FROM         display name <your-email@gmail.com>
  FIREBASE_CRED     absolute path to firebase service-account.json
  GOOGLE_CLIENT_ID  OAuth 2.0 Web client ID for Google Sign-In

FCM Setup:
  1. Create a Firebase project at https://console.firebase.google.com
  2. Project Settings → Service Accounts → Generate new private key
  3. Save the JSON file and set FIREBASE_CRED=/path/to/file.json
  4. Place google-services.json in ibdms_frontend/android/app/

SMTP Setup (Gmail):
  1. Enable 2FA on your Google account.
  2. Google Account → Security → App Passwords → Generate.
  3. Use the 16-char app password as SMTP_PASSWORD.
"""

import os
import re
import smtplib
import threading
import time
from email.mime.multipart import MIMEMultipart
from email.mime.text import MIMEText
from email.utils import formataddr, formatdate, make_msgid
from html import escape as html_escape
from typing import List, Optional

import httpx
from dotenv import load_dotenv

load_dotenv()

# ── Config from environment ───────────────────────────────────────────────────
SMTP_HOST = os.getenv("SMTP_HOST", "smtp.gmail.com")
SMTP_PORT = int(os.getenv("SMTP_PORT", "587"))
SMTP_USER = os.getenv("SMTP_USER", "").strip()
# Gmail app passwords are often copied with spaces — strip them for SMTP auth.
SMTP_PASSWORD = os.getenv("SMTP_PASSWORD", "").replace(" ", "").strip()
SMTP_FROM_NAME = os.getenv("SMTP_FROM_NAME", "IBDMS")
SMTP_REPLY_TO = os.getenv("SMTP_REPLY_TO", SMTP_USER).strip() or SMTP_USER
FIREBASE_CRED = os.getenv("FIREBASE_CRED", "")
# Set on hosts that block SMTP: mail then goes through Brevo's HTTPS API,
# using SMTP_USER as the (Brevo-verified) sender address.
BREVO_API_KEY = os.getenv("BREVO_API_KEY", "").strip()
BREVO_URL = "https://api.brevo.com/v3/smtp/email"

# ── FCM initialisation (lazy, so server starts even without Firebase setup) ──
_fcm_app = None
_fcm_lock = threading.Lock()


def _get_fcm_app():
    global _fcm_app
    if _fcm_app is not None:
        return _fcm_app
    with _fcm_lock:
        if _fcm_app is not None:
            return _fcm_app
        if not FIREBASE_CRED or not os.path.exists(FIREBASE_CRED):
            return None
        try:
            import firebase_admin
            from firebase_admin import credentials
            cred = credentials.Certificate(FIREBASE_CRED)
            _fcm_app = firebase_admin.initialize_app(cred)
            print("INFO:     Firebase Admin SDK initialised for FCM.")
        except Exception as exc:
            print(f"WARNING:  FCM init failed: {exc}")
            _fcm_app = None
    return _fcm_app


# ── SMTP helpers ──────────────────────────────────────────────────────────────

def _smtp_configured() -> bool:
    return bool(SMTP_USER and (SMTP_PASSWORD or BREVO_API_KEY))


def _html_to_plain(html: str) -> str:
    """Rough HTML-to-text fallback for multipart emails."""
    text = re.sub(r"<(script|style)[^>]*>.*?</\1>", " ", html, flags=re.I | re.S)
    text = re.sub(r"<br\s*/?>", "\n", text, flags=re.I)
    text = re.sub(r"</p>", "\n\n", text, flags=re.I)
    text = re.sub(r"<[^>]+>", " ", text)
    text = re.sub(r"[ \t]+", " ", text)
    text = re.sub(r"\n{3,}", "\n\n", text)
    return text.strip()


def _build_message(
    to: str,
    subject: str,
    html_body: str,
    text_body: Optional[str] = None,
    attachments: Optional[list] = None,
    inline_images: Optional[dict] = None,
) -> MIMEMultipart:
    """
    Build a deliverability-friendly MIME message.

    Gmail inbox placement improves when:
      - From/Reply-To match the authenticated SMTP account
      - Both text/plain and text/html parts are included
      - Subjects avoid spam triggers (URGENT, emojis, ALL CAPS)
    """
    # With attachments / inline images the body is nested:
    #   mixed( related( alternative(plain, html), images... ), files... )
    nested = bool(attachments or inline_images)
    msg = MIMEMultipart("mixed" if nested else "alternative")
    msg["Subject"] = subject
    msg["From"] = formataddr((SMTP_FROM_NAME, SMTP_USER))
    msg["To"] = to
    msg["Reply-To"] = SMTP_REPLY_TO
    msg["Date"] = formatdate(localtime=True)
    msg["Message-ID"] = make_msgid(domain=SMTP_USER.split("@")[-1])
    msg["MIME-Version"] = "1.0"
    msg["X-Mailer"] = "IBDMS"
    msg["Auto-Submitted"] = "auto-generated"

    plain = text_body or _html_to_plain(html_body)
    # RFC 2046: plain part first, then HTML.
    if not nested:
        msg.attach(MIMEText(plain, "plain", "utf-8"))
        msg.attach(MIMEText(html_body, "html", "utf-8"))
        return msg

    from email.mime.application import MIMEApplication
    from email.mime.image import MIMEImage

    related = MIMEMultipart("related")
    alternative = MIMEMultipart("alternative")
    alternative.attach(MIMEText(plain, "plain", "utf-8"))
    alternative.attach(MIMEText(html_body, "html", "utf-8"))
    related.attach(alternative)
    for cid, (data, subtype) in (inline_images or {}).items():
        image = MIMEImage(data, _subtype=subtype)
        image.add_header("Content-ID", f"<{cid}>")
        image.add_header("Content-Disposition", "inline", filename=f"{cid}.{subtype}")
        related.attach(image)
    msg.attach(related)
    for filename, data, subtype in attachments or []:
        part = MIMEApplication(data, _subtype=subtype)
        part.add_header("Content-Disposition", "attachment", filename=filename)
        msg.attach(part)
    return msg


def _email_shell(title: str, body_html: str) -> str:
    """Consistent, lightweight HTML wrapper (no emojis / spam triggers)."""
    return f"""<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>{html_escape(title)}</title>
</head>
<body style="margin:0;padding:0;background:#f6f6f6;font-family:Arial,Helvetica,sans-serif;">
  <table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="background:#f6f6f6;padding:24px 0;">
    <tr>
      <td align="center">
        <table role="presentation" width="560" cellspacing="0" cellpadding="0" style="background:#ffffff;border:1px solid #e8e8e8;border-radius:8px;">
          <tr>
            <td style="padding:24px 28px;">
              <p style="margin:0 0 16px;font-size:18px;font-weight:bold;color:#B71C1C;">{html_escape(title)}</p>
              {body_html}
              <hr style="border:none;border-top:1px solid #eee;margin:24px 0;">
              <p style="margin:0;font-size:12px;color:#888;line-height:1.5;">
                IBDMS — Intelligent Blood Donor Management System<br>
                Sent by {html_escape(SMTP_USER)}
              </p>
            </td>
          </tr>
        </table>
      </td>
    </tr>
  </table>
</body>
</html>"""


_EMAIL_LOG = os.path.join(os.path.dirname(os.path.dirname(__file__)), "logs", "email.log")


def _log_email(outcome: str, to: str, subject: str) -> None:
    """Print and append to logs/email.log, so a missing email can be traced."""
    name, _, domain = to.partition("@")
    line = f"{__import__('datetime').datetime.now():%Y-%m-%d %H:%M:%S} {outcome} | {name[:2]}***@{domain} | {subject}"
    print(f"INFO:  [Email] {line}", flush=True)
    try:
        os.makedirs(os.path.dirname(_EMAIL_LOG), exist_ok=True)
        with open(_EMAIL_LOG, "a", encoding="utf-8") as fh:
            fh.write(line + "\n")
    except OSError:
        pass


def _send_via_brevo(
    to: str,
    subject: str,
    html_body: str,
    text_body: Optional[str],
    attempts: int,
    attachments: Optional[list] = None,
) -> bool:
    payload = {
        "sender": {"name": SMTP_FROM_NAME, "email": SMTP_USER},
        "replyTo": {"email": SMTP_REPLY_TO},
        "to": [{"email": to}],
        "subject": subject,
        "htmlContent": html_body,
        "textContent": text_body or _html_to_plain(html_body),
    }
    if attachments:
        import base64

        payload["attachment"] = [
            {"name": name, "content": base64.b64encode(data).decode("ascii")}
            for name, data, _subtype in attachments
        ]
    for attempt in range(1, attempts + 1):
        try:
            res = httpx.post(
                BREVO_URL, json=payload, headers={"api-key": BREVO_API_KEY}, timeout=20
            )
            if res.status_code < 300:
                _log_email("ACCEPTED by mail service", to, subject)
                return True
            _log_email(f"FAILED attempt {attempt}/{attempts}: HTTP {res.status_code}", to, subject)
            if res.status_code < 500 and res.status_code != 429:
                return False  # a wrong key or unverified sender will not fix itself
        except Exception as exc:
            _log_email(f"FAILED attempt {attempt}/{attempts}: {type(exc).__name__}", to, subject)
        if attempt < attempts:
            time.sleep(3 * attempt)
    return False


def _send_email_sync(
    to: str,
    subject: str,
    html_body: str,
    text_body: Optional[str] = None,
    attempts: int = 3,
    attachments: Optional[list] = None,
    inline_images: Optional[dict] = None,
) -> bool:
    """
    Blocking send with retries. True once the mail service accepts it.

    `attachments` is a list of (filename, bytes, subtype) such as
    ("a.pdf", data, "pdf"); `inline_images` maps a Content-ID to
    (bytes, "png") for <img src="cid:...">.  Brevo's API has no CID support,
    so inline images are only sent over SMTP.
    """
    if not _smtp_configured():
        _log_email("SKIPPED (SMTP not configured)", to, subject)
        return False
    if BREVO_API_KEY:
        return _send_via_brevo(to, subject, html_body, text_body, attempts, attachments)
    for attempt in range(1, attempts + 1):
        try:
            msg = _build_message(
                to, subject, html_body, text_body=text_body,
                attachments=attachments, inline_images=inline_images,
            )
            with smtplib.SMTP(SMTP_HOST, SMTP_PORT, timeout=20) as server:
                server.ehlo()
                server.starttls()
                server.ehlo()
                server.login(SMTP_USER, SMTP_PASSWORD)
                server.sendmail(SMTP_USER, [to], msg.as_string())
            _log_email("ACCEPTED by mail server", to, subject)
            return True
        except smtplib.SMTPRecipientsRefused as exc:
            _log_email(f"REFUSED recipient: {exc}"[:300], to, subject)
            return False
        except Exception as exc:
            _log_email(f"FAILED attempt {attempt}/{attempts}: {type(exc).__name__}: {exc}"[:300], to, subject)
            if attempt < attempts:
                time.sleep(3 * attempt)
    return False


def send_email(
    to: str,
    subject: str,
    html_body: str,
    text_body: Optional[str] = None,
) -> None:
    """Non-blocking: dispatches SMTP send in a daemon thread."""
    t = threading.Thread(
        target=_send_email_sync,
        args=(to, subject, html_body, text_body),
        daemon=True,
    )
    t.start()


# ── Templated email senders ───────────────────────────────────────────────────

def send_login_alert(to: str, user_name: str) -> None:
    safe_name = html_escape(user_name)
    when = __import__("datetime").datetime.utcnow().strftime("%Y-%m-%d %H:%M UTC")
    subject = "IBDMS sign-in notification"
    body = f"""
      <p style="margin:0 0 12px;color:#333;">Hello {safe_name},</p>
      <p style="margin:0 0 12px;color:#333;">
        A new sign-in to your IBDMS account was detected on <strong>{when}</strong>.
      </p>
      <p style="margin:0;color:#333;">
        If this was not you, please reset your password in the app.
      </p>
    """
    text = (
        f"Hello {user_name},\n\n"
        f"A new sign-in to your IBDMS account was detected on {when}.\n\n"
        "If this was not you, please reset your password in the app.\n"
    )
    send_email(to, subject, _email_shell("Sign-in notification", body), text_body=text)


def send_forgot_password_email(to: str, user_name: str, otp: str) -> None:
    safe_name = html_escape(user_name)
    subject = "IBDMS password reset code"
    body = f"""
      <p style="margin:0 0 12px;color:#333;">Hello {safe_name},</p>
      <p style="margin:0 0 16px;color:#333;">
        Use this verification code to reset your password. It expires in 15 minutes.
      </p>
      <p style="margin:0 0 16px;font-size:28px;font-weight:bold;letter-spacing:6px;color:#B71C1C;">{html_escape(otp)}</p>
      <p style="margin:0;color:#333;">
        If you did not request a password reset, you can safely ignore this email.
      </p>
    """
    text = (
        f"Hello {user_name},\n\n"
        f"Your IBDMS password reset code is: {otp}\n"
        "This code expires in 15 minutes.\n\n"
        "If you did not request this, you can ignore this email.\n"
    )
    send_email(to, subject, _email_shell("Password reset code", body), text_body=text)


def send_donation_code_email(
    to: str,
    recipient_name: str,
    donor_name: str,
    blood_group: str,
    code: str,
) -> None:
    """Emails the recipient the one-time code they read to the donor at hand-off."""
    safe_recipient = html_escape(recipient_name)
    safe_donor = html_escape(donor_name)
    subject = "Your IBDMS donation confirmation code"
    body = f"""
      <p style="margin:0 0 12px;color:#333;">Hello {safe_recipient},</p>
      <p style="margin:0 0 16px;color:#333;">
        <strong>{safe_donor}</strong> has agreed to donate
        <strong>{html_escape(blood_group)}</strong> blood for your request.
      </p>
      <p style="margin:0 0 8px;color:#333;">
        When you meet, give the donor this confirmation code so they can verify
        the donation in the app:
      </p>
      <p style="margin:0 0 16px;font-size:30px;font-weight:bold;letter-spacing:8px;color:#B71C1C;">{html_escape(code)}</p>
      <p style="margin:0;color:#777;font-size:13px;">
        Share it only with this donor, and only at the time of donation.
      </p>
    """
    text = (
        f"Hello {recipient_name},\n\n"
        f"{donor_name} has agreed to donate for your {blood_group} request.\n\n"
        f"Give the donor this confirmation code at the meeting point so they can "
        f"verify the donation in the app:\n\n    {code}\n\n"
        "Share it only with this donor, and only at the time of donation.\n"
    )
    send_email(to, subject, _email_shell("Donation confirmation code", body), text_body=text)


def _detail_rows(rows: List[tuple]) -> tuple:
    """(label, value) pairs as an HTML table and as plain text."""
    cells = "".join(
        f'<tr><td style="padding:4px 16px 4px 0;color:#777;">{html_escape(k)}</td>'
        f'<td style="padding:4px 0;color:#222;font-weight:bold;">{html_escape(str(v))}</td></tr>'
        for k, v in rows
    )
    table = f'<table role="presentation" style="margin:0 0 16px;font-size:14px;">{cells}</table>'
    return table, "\n".join(f"{k}: {v}" for k, v in rows)


def send_donation_completed_donor_email(
    to: str,
    donor_name: str,
    rows: List[tuple],
    rest_days: int,
    eligible_date: str,
) -> None:
    """Thank-you letter to the donor, with the rest period."""
    paragraphs = [
        "Thank you for donating blood. Your donation has been successfully "
        "completed and confirmed.",
        "You gave your time and a part of yourself to help someone in urgent "
        "need. Acts like yours give patients and their families hope, and we are "
        "truly grateful to have you in the IBDMS donor community.",
    ]
    notice = (
        f"As per our system policy, you cannot donate blood for the next "
        f"{rest_days} days. You will be able to donate again from {eligible_date}."
    )
    care = [
        "Drink plenty of fluids over the next day or two.",
        "Avoid heavy lifting and strenuous exercise for the rest of the day.",
        "Eat iron-rich foods such as lentils, spinach, dates and lean meat.",
        "If you feel unwell, dizzy or notice unusual bruising, contact a doctor.",
    ]
    table, plain_rows = _detail_rows(rows)
    p = "".join(f'<p style="margin:0 0 12px;color:#333;line-height:1.6;">{x}</p>' for x in paragraphs)
    tips = "".join(f"<li>{x}</li>" for x in care)
    body = f"""
      <p style="margin:0 0 12px;color:#333;">Dear {html_escape(donor_name)},</p>
      {p}
      <p style="margin:16px 0 8px;color:#333;font-weight:bold;">Donation details</p>
      {table}
      <p style="margin:0 0 16px;padding:12px;background:#fdecec;border-radius:6px;color:#B71C1C;line-height:1.5;">{html_escape(notice)}</p>
      <p style="margin:0 0 6px;color:#333;font-weight:bold;">Taking care of yourself</p>
      <ul style="margin:0 0 16px;padding-left:20px;color:#333;line-height:1.6;">{tips}</ul>
      <p style="margin:0;color:#333;line-height:1.6;">With sincere gratitude,<br>The IBDMS Team</p>
    """
    text = "\n\n".join(
        [f"Dear {donor_name},", *paragraphs, "Donation details\n" + plain_rows, notice,
         "Taking care of yourself\n" + "\n".join(f"- {x}" for x in care),
         "With sincere gratitude,\nThe IBDMS Team"]
    )
    send_email(to, "Thank you for your blood donation - IBDMS",
               _email_shell("Thank you for saving a life", body), text_body=text)


def send_donation_completed_recipient_email(
    to: str,
    recipient_name: str,
    rows: List[tuple],
) -> None:
    """Confirmation and good wishes to the recipient."""
    paragraphs = [
        "We are pleased to confirm that you have successfully received a blood "
        "donation through IBDMS.",
        "Thank you for placing your trust in us. We sincerely wish you, or your "
        "loved one, a smooth and speedy recovery.",
    ]
    outro = (
        "If you can, please encourage family and friends to register as donors, "
        "so that the next person in need can find help just as quickly."
    )
    table, plain_rows = _detail_rows(rows)
    p = "".join(f'<p style="margin:0 0 12px;color:#333;line-height:1.6;">{x}</p>' for x in paragraphs)
    body = f"""
      <p style="margin:0 0 12px;color:#333;">Dear {html_escape(recipient_name)},</p>
      {p}
      <p style="margin:16px 0 8px;color:#333;font-weight:bold;">Donation details</p>
      {table}
      <p style="margin:0 0 16px;color:#333;line-height:1.6;">{outro}</p>
      <p style="margin:0;color:#333;line-height:1.6;">With warm wishes,<br>The IBDMS Team</p>
    """
    text = "\n\n".join(
        [f"Dear {recipient_name},", *paragraphs, "Donation details\n" + plain_rows,
         outro, "With warm wishes,\nThe IBDMS Team"]
    )
    send_email(to, "Your blood donation has been received - IBDMS",
               _email_shell("Blood donation received", body), text_body=text)


def notify_dual_match_found(
    recipient_token: Optional[str],
    donor_token: Optional[str],
    distance_km: float,
    blood_group: str,
    match_id: int,
    request_id: int,
) -> None:
    """
    Alert the invited donor. The recipient is deliberately NOT notified here:
    an invitation is not a found donor. The recipient is told only when a donor
    accepts (see alerts_routes._finalize_accept). `recipient_token` is kept in
    the signature for caller compatibility.
    """
    data = {
        "type": "match_found",
        "match_id": str(match_id),
        "request_id": str(request_id),
        "blood_group": blood_group,
        "distance_km": str(distance_km),
    }
    if donor_token:
        send_fcm_push(
            donor_token,
            "Urgent blood request nearby",
            f"Urgent! A patient nearby needs {blood_group} blood. View request.",
            data={**data, "role": "donor"},
        )


def send_blood_request_alert(
    donor_emails: List[str],
    requester_name: str,
    blood_group: str,
    location_hint: str,
    request_id: int,
) -> None:
    """Send blood-request notification to alerted donors (any blood group)."""
    safe_group = html_escape(blood_group)
    safe_location = html_escape(location_hint)
    subject = f"IBDMS blood donation request ({blood_group})"
    body = f"""
      <p style="margin:0 0 12px;color:#333;">
        A patient near you needs blood group <strong>{safe_group}</strong>.
      </p>
      <p style="margin:0 0 8px;color:#333;"><strong>Location:</strong> {safe_location}</p>
      <p style="margin:0 0 12px;color:#333;"><strong>Request ID:</strong> #{request_id}</p>
      <p style="margin:0;color:#333;">
        If you are available and eligible, please open the IBDMS app to respond.
        If your blood group differs, you can still help as a replacement donor.
      </p>
    """
    text = (
        f"A patient near you needs blood group {blood_group}.\n"
        f"Location: {location_hint}\n"
        f"Request ID: #{request_id}\n\n"
        "If you are available and eligible, please open the IBDMS app to respond.\n"
        "If your blood group differs, you can still help as a replacement donor.\n"
    )
    html = _email_shell("Blood donation request", body)
    for email in donor_emails:
        if email and "@" in email:
            send_email(email, subject, html, text_body=text)


def send_donor_accept_confirmation_email(
    to: str,
    donor_name: str,
    recipient_name: str,
    blood_group: str,
    request_lat: float,
    request_lon: float,
    request_id: int,
) -> None:
    """Donor-facing email after they accept a match — includes routing coordinates."""
    safe_donor = html_escape(donor_name)
    safe_recipient = html_escape(recipient_name)
    safe_group = html_escape(blood_group)
    subject = f"IBDMS — match confirmed ({blood_group})"
    body = f"""
      <p style="margin:0 0 12px;color:#333;">Hello {safe_donor},</p>
      <p style="margin:0 0 12px;color:#333;">
        Thank you for accepting the emergency blood request for group
        <strong>{safe_group}</strong>.
      </p>
      <p style="margin:0 0 8px;color:#333;"><strong>Recipient:</strong> {safe_recipient}</p>
      <p style="margin:0 0 8px;color:#333;"><strong>Request ID:</strong> #{request_id}</p>
      <p style="margin:0 0 16px;color:#333;">
        <strong>Meeting point:</strong>
        {request_lat:.5f}, {request_lon:.5f}
      </p>
      <p style="margin:0;color:#B71C1C;font-weight:bold;">
        Open the IBDMS app for turn-by-turn routing and live contact details.
      </p>
    """
    text = (
        f"Hello {donor_name},\n\n"
        f"You accepted request #{request_id} for blood group {blood_group}.\n"
        f"Recipient: {recipient_name}\n"
        f"Coordinates: {request_lat:.5f}, {request_lon:.5f}\n\n"
        "Open the IBDMS app for routing.\n"
    )
    send_email(to, subject, _email_shell("Match confirmed — thank you", body), text_body=text)


def send_recipient_match_accepted_email(
    to: str,
    recipient_name: str,
    donor_name: str,
    donor_phone: str,
    blood_group: str,
    request_lat: float,
    request_lon: float,
    request_id: int,
) -> None:
    """Recipient-facing email when a donor accepts — contact + coordinates revealed."""
    safe_recipient = html_escape(recipient_name)
    safe_donor = html_escape(donor_name)
    safe_phone = html_escape(donor_phone or "See IBDMS app")
    safe_group = html_escape(blood_group)
    subject = f"IBDMS — a donor accepted your {blood_group} request"
    body = f"""
      <p style="margin:0 0 12px;color:#333;">Hello {safe_recipient},</p>
      <p style="margin:0 0 12px;color:#333;">
        Good news — <strong>{safe_donor}</strong> has accepted your emergency
        blood request for group <strong>{safe_group}</strong>.
      </p>
      <table role="presentation" cellspacing="0" cellpadding="0"
             style="margin:16px 0;background:#FEF2F2;border-radius:8px;width:100%;">
        <tr>
          <td style="padding:16px;">
            <p style="margin:0 0 6px;color:#333;"><strong>Donor contact:</strong> {safe_phone}</p>
            <p style="margin:0 0 6px;color:#333;"><strong>Request ID:</strong> #{request_id}</p>
            <p style="margin:0;color:#333;">
              <strong>Your location:</strong> {request_lat:.5f}, {request_lon:.5f}
            </p>
          </td>
        </tr>
      </table>
      <p style="margin:0;color:#333;">
        Open IBDMS to coordinate pickup and view the donor on the map.
      </p>
    """
    text = (
        f"Hello {recipient_name},\n\n"
        f"{donor_name} accepted your {blood_group} request #{request_id}.\n"
        f"Donor phone: {donor_phone or 'See app'}\n"
        f"Location: {request_lat:.5f}, {request_lon:.5f}\n"
    )
    send_email(
        to,
        subject,
        _email_shell("Donor match accepted", body),
        text_body=text,
    )


# ── FCM Push Notifications ────────────────────────────────────────────────────

def send_fcm_push(
    fcm_token: str,
    title: str,
    body: str,
    data: Optional[dict] = None,
) -> bool:
    """Send a push notification to a single device. Returns True on success."""
    app = _get_fcm_app()
    if app is None:
        return False
    try:
        from firebase_admin import messaging
        msg = messaging.Message(
            notification=messaging.Notification(title=title, body=body),
            data={k: str(v) for k, v in (data or {}).items()},
            token=fcm_token,
            android=messaging.AndroidConfig(priority="high"),
        )
        messaging.send(msg)
        return True
    except Exception as exc:
        print(f"WARNING: [FCM] Push failed -> {fcm_token[:20]}...: {exc}")
        return False


def broadcast_blood_request_push(
    donor_tokens: List[str],
    blood_group: str,
    location_hint: str,
    request_id: int,
) -> int:
    """
    Broadcast an FCM push notification to all matched donors.
    Returns the count of successfully sent pushes.
    """
    if not donor_tokens:
        return 0
    app = _get_fcm_app()
    if app is None:
        print("INFO:  [FCM] Firebase not configured — push notifications skipped.")
        return 0

    try:
        from firebase_admin import messaging
        message = messaging.MulticastMessage(
            notification=messaging.Notification(
                title=f"Urgent: {blood_group} blood needed nearby",
                body=f"A patient within your alert radius needs {blood_group} blood. Tap to respond.",
            ),
            data={
                "request_id": str(request_id),
                "blood_group": blood_group,
                "type": "blood_request",
            },
            tokens=donor_tokens[:500],  # FCM multicast limit
            android=messaging.AndroidConfig(priority="high"),
        )
        response = messaging.send_each_for_multicast(message)
        success_count = response.success_count
        print(
            f"INFO:  [FCM] Broadcast: {success_count}/{len(donor_tokens)} "
            f"pushes sent for request #{request_id}"
        )
        return success_count
    except Exception as exc:
        print(f"WARNING: [FCM] Broadcast error: {exc}")
        return 0


def init_notifications() -> None:
    """Call once at app startup to eagerly initialise FCM and verify SMTP."""
    _get_fcm_app()
    if _smtp_configured():
        print(f"INFO:     SMTP email engine ready (host: {SMTP_HOST}).")
        if _verify_smtp_login():
            print("INFO:     SMTP login verified.")
        else:
            print(
                "WARNING:  SMTP login failed — emails will not be delivered. "
                "Check SMTP_USER / SMTP_PASSWORD (Gmail App Password, no spaces)."
            )
    else:
        print("INFO:     SMTP not configured — email notifications disabled.")


def _verify_smtp_login() -> bool:
    """Quick SMTP auth check at startup; does not send mail."""
    try:
        with smtplib.SMTP(SMTP_HOST, SMTP_PORT, timeout=15) as server:
            server.ehlo()
            server.starttls()
            server.ehlo()
            server.login(SMTP_USER, SMTP_PASSWORD)
        return True
    except Exception as exc:
        print(f"WARNING: [Email] SMTP login check failed: {exc}")
        return False

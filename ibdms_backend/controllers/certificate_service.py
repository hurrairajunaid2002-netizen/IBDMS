"""
Certificates of Appreciation for donors.

Flow
  1. `schedule_certificate` runs when a donation is recorded and stores a
     PENDING certificate that falls due 8-9 hours later.
  2. A background worker (`start_certificate_worker`) checks every minute.  A due
     certificate is ISSUED (the donor can then download it in the app) and the
     PDF is emailed.  A failed email is retried a few times.
  3. Because the due time is stored in the database, a server restart or a few
     hours offline never loses a certificate: it is issued on the next start.

Settings (all optional, in .env)
  CERTIFICATE_DELAY_MIN_MINUTES   default 480  (8 hours)
  CERTIFICATE_DELAY_MAX_MINUTES   default 540  (9 hours)  - set both to 1 to test
  CERTIFICATE_VERIFY_URL          where the QR code points, default
                                  <NGROK_BASE_URL>/verify, else https://ibdms.app/verify
"""

from __future__ import annotations

import hashlib
import hmac
import os
import random
import threading
import time
from datetime import date, datetime, timedelta
from html import escape as esc
from typing import Optional

from sqlalchemy.orm import Session

from config import settings as app_settings
from config.database import SessionLocal
from controllers.certificate_pdf import (
    pretty_date,
    render_certificate_pdf,
    render_certificate_png,
)
from controllers.matching_engine import DONATION_DEFERRAL_DAYS
from controllers.notification_controller import (
    BREVO_API_KEY,
    _send_email_sync,
    _smtp_configured,
    send_fcm_push,
)
from models.certificate import DonationCertificate
from models.history import DonorDonationHistory
from models.user import User

DELAY_MIN_MINUTES = int(os.getenv("CERTIFICATE_DELAY_MIN_MINUTES", "480"))
DELAY_MAX_MINUTES = int(os.getenv("CERTIFICATE_DELAY_MAX_MINUTES", "540"))
MAX_EMAIL_ATTEMPTS = 5
RETRY_MINUTES = 15
POLL_SECONDS = 60

PENDING = "PENDING"
ISSUED = "ISSUED"

# Addresses that can never receive mail (demo data, tests).  Those donors still
# get their certificate in the app; no email is attempted.
_UNDELIVERABLE_DOMAINS = ("example.com", "example.net", "example.org", "localhost")
_UNDELIVERABLE_SUFFIXES = (".test", ".invalid", ".example", ".localhost")


def is_undeliverable(email: Optional[str]) -> bool:
    domain = (email or "").rpartition("@")[2].strip().lower()
    return (
        not domain
        or domain in _UNDELIVERABLE_DOMAINS
        or domain.endswith(_UNDELIVERABLE_SUFFIXES)
    )


# ── links and tokens ─────────────────────────────────────────────────────────

def verify_base_url() -> str:
    explicit = os.getenv("CERTIFICATE_VERIFY_URL", "").strip().rstrip("/")
    if explicit:
        return explicit
    if app_settings.NGROK_BASE_URL:
        return f"{app_settings.NGROK_BASE_URL}/verify"
    return "https://ibdms.app/verify"


def public_base_url() -> str:
    return app_settings.get_public_base_url().rstrip("/")


def make_token(cert: DonationCertificate) -> str:
    """Unguessable key that lets whoever holds the certificate open its page / PDF."""
    msg = f"cert:{cert.certificate_id}:{cert.certificate_no}".encode()
    return hmac.new(app_settings.JWT_SECRET.encode(), msg, hashlib.sha256).hexdigest()[:24]


def token_ok(cert: DonationCertificate, token: Optional[str]) -> bool:
    return bool(token) and hmac.compare_digest(make_token(cert), token)


def verify_url(cert: DonationCertificate) -> str:
    return f"{verify_base_url()}/{cert.certificate_no}?t={make_token(cert)}"


def download_url(cert: DonationCertificate, base: Optional[str] = None) -> str:
    base = (base or public_base_url()).rstrip("/")
    return f"{base}/api/certificates/{cert.certificate_id}/file?t={make_token(cert)}"


# ── scheduling ───────────────────────────────────────────────────────────────

def _random_delay() -> timedelta:
    low, high = sorted((DELAY_MIN_MINUTES, DELAY_MAX_MINUTES))
    return timedelta(minutes=random.uniform(low, high))


def schedule_certificate(db: Session, donation: DonorDonationHistory, user_id: int) -> None:
    """
    Queue the certificate for a freshly recorded donation (caller commits).
    Idempotent, and never allowed to break the donation itself.
    """
    try:
        with db.begin_nested():
            if db.query(DonationCertificate).filter_by(donation_id=donation.donation_id).first():
                return
            user = db.query(User).filter(User.user_id == user_id).first()
            if not user:
                return
            cert = DonationCertificate(
                donation_id=donation.donation_id,
                donor_user_id=user_id,
                donor_name=(user.full_name or "Valued Donor")[:100],
                blood_group=user.blood_group,
                donated_on=donation.donated_on,
                status=PENDING,
                send_at=datetime.utcnow() + _random_delay(),
            )
            db.add(cert)
            db.flush()
            cert.certificate_no = f"IBDMS-{cert.donated_on.year}-{cert.certificate_id:05d}"
    except Exception as exc:  # a certificate problem must never fail a donation
        print(f"WARNING: [Certificate] could not schedule: {type(exc).__name__}: {exc}", flush=True)


# ── rendering ────────────────────────────────────────────────────────────────

def build_pdf(cert: DonationCertificate) -> bytes:
    return render_certificate_pdf(
        donor_name=cert.donor_name,
        blood_group=cert.blood_group or "-",
        donated_on=cert.donated_on,
        issued_on=cert.issued_on or date.today(),
        certificate_no=cert.certificate_no or "IBDMS",
        verify_url=verify_url(cert),
    )


def _first_name(full_name: str) -> str:
    return (full_name or "Donor").split()[0]


def build_email_html(
    cert: DonationCertificate,
    *,
    preview_cid: Optional[str],
    logo_cid: Optional[str],
    link_download: Optional[str],
    link_verify: Optional[str],
) -> str:
    """The email from the approved design (table layout so mail apps render it)."""
    first = esc(_first_name(cert.donor_name))
    donated = esc(pretty_date(cert.donated_on))
    next_date = esc(pretty_date(cert.donated_on + timedelta(days=DONATION_DEFERRAL_DAYS)))
    group = esc(cert.blood_group or "-")
    number = esc(cert.certificate_no or "")
    serif = "Georgia,'Times New Roman',serif"
    sans = "'Segoe UI',Helvetica,Arial,sans-serif"

    logo = (
        f'<img src="cid:{logo_cid}" width="58" height="58" alt="IBDMS" '
        'style="display:block;border-radius:29px;background:#ffffff;">'
        if logo_cid
        else ""
    )
    preview = (
        f'<tr><td style="padding:0 36px 22px;"><table width="100%" cellspacing="0" '
        f'cellpadding="0" style="background:#f3eee8;border:1px solid #e6dfd2;">'
        f'<tr><td style="padding:16px;"><img src="cid:{preview_cid}" width="100%" '
        f'alt="Your IBDMS certificate of appreciation" '
        f'style="display:block;width:100%;height:auto;border:0;"></td></tr></table></td></tr>'
        if preview_cid
        else ""
    )

    def button(label: str, href: Optional[str], solid: bool) -> str:
        if not href:
            return ""
        bg, fg = ("#9b0f1f", "#ffffff") if solid else ("#ffffff", "#9b0f1f")
        return (
            f'<td width="50%" style="padding:0 6px;"><a href="{esc(href)}" '
            f'style="display:block;text-align:center;background:{bg};color:{fg};'
            f'border:2px solid #9b0f1f;padding:14px 8px;font:bold 15px {sans};'
            f'text-decoration:none;">{label}</a></td>'
        )

    buttons = button("Download certificate (PDF)", link_download, True) + button(
        "Verify online", link_verify, False
    )
    buttons_row = (
        f'<tr><td style="padding:0 30px 22px;"><table width="100%" cellspacing="0" '
        f'cellpadding="0"><tr>{buttons}</tr></table></td></tr>'
        if buttons
        else ""
    )
    verify_line = (
        f'can be verified at <a href="{esc(link_verify)}" style="color:#e6c25c;">'
        f"{esc(verify_base_url().replace('https://', '').replace('http://', ''))}</a>."
        if link_verify
        else "is recorded in the IBDMS system."
    )

    return f"""<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Your IBDMS certificate of appreciation</title></head>
<body style="margin:0;padding:0;background:#f2ede7;">
<table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="background:#f2ede7;padding:24px 0;">
<tr><td align="center">
<table role="presentation" width="620" cellspacing="0" cellpadding="0" style="width:620px;max-width:100%;background:#ffffff;">
  <tr><td style="background:#9b0f1f;border-bottom:4px solid #c7a34d;padding:22px 30px;">
    <table cellspacing="0" cellpadding="0"><tr>
      <td style="padding-right:16px;">{logo}</td>
      <td style="font-family:{sans};">
        <div style="color:#ffffff;font-size:21px;font-weight:bold;letter-spacing:4px;">IBDMS</div>
        <div style="color:#f6dcd9;font-size:13px;padding-top:3px;">Intelligent Blood Donation Management System</div>
      </td></tr></table>
  </td></tr>
  <tr><td style="padding:34px 36px 8px;font-family:{sans};">
    <div style="color:#9a7b2f;font-size:12px;font-weight:bold;letter-spacing:3px;">DONATION VERIFIED</div>
    <div style="font-family:{serif};color:#8e0e1b;font-size:34px;font-weight:bold;padding:10px 0 12px;">You&rsquo;re a Life Saver, {first}!</div>
    <div style="color:#3a3a44;font-size:16px;line-height:1.6;">Your blood donation on <b>{donated}</b> has been confirmed in IBDMS. As a token of our gratitude, your e-certificate of appreciation is attached to this email.</div>
  </td></tr>
  <tr><td style="height:24px;line-height:24px;">&nbsp;</td></tr>
  {preview}
  {buttons_row}
  <tr><td style="padding:0 36px;"><table width="100%" cellspacing="0" cellpadding="0" style="border-top:1px solid #e8e2d6;border-bottom:1px solid #e8e2d6;">
    <tr>
      <td width="50%" align="center" style="padding:20px 8px;border-right:1px solid #e8e2d6;">
        <div style="font-family:{serif};color:#8e0e1b;font-size:32px;font-weight:bold;">Up to 3</div>
        <div style="font-family:{sans};color:#6b6b75;font-size:13px;line-height:1.4;">lives your donation<br>can help save</div></td>
      <td width="50%" align="center" style="padding:20px 8px;">
        <div style="font-family:{serif};color:#2a2a33;font-size:32px;font-weight:bold;">{group}</div>
        <div style="font-family:{sans};color:#6b6b75;font-size:13px;line-height:1.4;">blood group<br>donated</div></td>
    </tr></table></td></tr>
  <tr><td style="padding:22px 36px 4px;"><table width="100%" cellspacing="0" cellpadding="0" style="background:#fbf1f1;">
    <tr><td style="padding:18px 20px;font-family:{sans};color:#3a3a44;font-size:15px;line-height:1.6;">
      You&rsquo;ll be eligible to donate again from <b>{next_date}</b>. IBDMS will remind you when it&rsquo;s time &mdash; until then, rest well and stay hydrated.
    </td></tr></table></td></tr>
  <tr><td style="padding:22px 36px 30px;font-family:{sans};color:#3a3a44;font-size:15px;">
    With gratitude,
    <div style="font-family:'Brush Script MT','Segoe Script',cursive;font-style:italic;font-size:30px;color:#2a2a33;padding-top:4px;">The IBDMS Team</div>
  </td></tr>
  <tr><td style="background:#2a2a30;padding:20px 36px;font-family:{sans};color:#e8e8ea;font-size:13px;line-height:1.6;">
    This is a system-generated certificate issued by IBDMS and does not require a signature.<br>
    Certificate ID <b>{number}</b> {verify_line}
    <div style="color:#9a9aa2;font-size:12px;padding-top:6px;">IBDMS &middot; Iqra University &middot; Karachi, Pakistan</div>
  </td></tr>
</table>
</td></tr></table>
</body></html>"""


def _email_plain(cert: DonationCertificate) -> str:
    return (
        f"You're a Life Saver, {_first_name(cert.donor_name)}!\n\n"
        f"Your blood donation on {pretty_date(cert.donated_on)} has been confirmed in IBDMS. "
        "As a token of our gratitude, your e-certificate of appreciation is attached.\n\n"
        f"Certificate no. {cert.certificate_no}\n"
        f"You'll be eligible to donate again from "
        f"{pretty_date(cert.donated_on + timedelta(days=DONATION_DEFERRAL_DAYS))}.\n\n"
        "With gratitude,\nThe IBDMS Team\n"
    )


def _logo_png() -> Optional[bytes]:
    try:
        from controllers.certificate_pdf import _LOGO
        from PIL import Image
        import io

        img = Image.open(_LOGO).convert("RGBA")
        canvas = Image.new("RGBA", (180, 180), "white")
        img.thumbnail((140, 140))
        canvas.paste(img, ((180 - img.width) // 2, (180 - img.height) // 2), img)
        out = io.BytesIO()
        canvas.convert("RGB").save(out, format="PNG")
        return out.getvalue()
    except Exception:
        return None


def send_certificate_email(cert: DonationCertificate, to: str, pdf: bytes) -> bool:
    """Email the certificate; True once the mail service accepts it."""
    inline: dict = {}
    # Brevo's HTTP API cannot embed CID images, so those are SMTP-only.
    if not BREVO_API_KEY:
        preview = render_certificate_png(pdf, 1100)
        if preview:
            inline["certpreview"] = (preview, "png")
        logo = _logo_png()
        if logo:
            inline["ibdmslogo"] = (logo, "png")
    link_verify = verify_url(cert) if verify_base_url().startswith("http") else None
    html = build_email_html(
        cert,
        preview_cid="certpreview" if "certpreview" in inline else None,
        logo_cid="ibdmslogo" if "ibdmslogo" in inline else None,
        link_download=download_url(cert),
        link_verify=link_verify,
    )
    return _send_email_sync(
        to,
        "Your IBDMS certificate of appreciation",
        html,
        text_body=_email_plain(cert),
        attachments=[(f"IBDMS-Certificate-{cert.certificate_no}.pdf", pdf, "pdf")],
        inline_images=inline or None,
    )


# ── the worker ───────────────────────────────────────────────────────────────

def process_due_certificates() -> int:
    """Issue and email everything that is due. Returns how many were handled."""
    db = SessionLocal()
    handled = 0
    try:
        now = datetime.utcnow()
        due = (
            db.query(DonationCertificate)
            .filter(
                DonationCertificate.send_at <= now,
                (DonationCertificate.status == PENDING)
                | (
                    (DonationCertificate.status == ISSUED)
                    & (DonationCertificate.emailed.is_(False))
                    & (DonationCertificate.attempts < MAX_EMAIL_ATTEMPTS)
                ),
            )
            .order_by(DonationCertificate.send_at)
            .limit(60)
            .all()
        )
        for cert in due:
            handled += 1
            try:
                _issue_one(db, cert)
            except Exception as exc:
                db.rollback()
                print(f"WARNING: [Certificate] {cert.certificate_no}: {type(exc).__name__}: {exc}", flush=True)
    finally:
        db.close()
    return handled


def _issue_one(db: Session, cert: DonationCertificate) -> None:
    newly_issued = cert.status == PENDING
    if newly_issued:
        cert.status = ISSUED
        cert.issued_on = date.today()
        db.commit()  # downloadable in the app from now on, whatever happens to the email

    user = db.query(User).filter(User.user_id == cert.donor_user_id).first()
    if not _smtp_configured() or not user or is_undeliverable(user.email):
        # Nothing to retry; the in-app download still works.
        cert.attempts = MAX_EMAIL_ATTEMPTS
        if not user:
            cert.last_error = "donor not found"
        elif not _smtp_configured():
            cert.last_error = "email not configured"
        else:
            cert.last_error = "demo address, not emailed"
        db.commit()
    else:
        ok = send_certificate_email(cert, user.email, build_pdf(cert))
        cert.attempts += 1
        if ok:
            cert.emailed = True
            cert.last_error = None
        else:
            cert.last_error = "email service did not accept the message"
            cert.send_at = datetime.utcnow() + timedelta(minutes=RETRY_MINUTES * cert.attempts)
        db.commit()

    if newly_issued and user and user.fcm_token:
        send_fcm_push(
            user.fcm_token,
            "Your donation certificate is ready",
            "Thank you for donating blood. Your certificate of appreciation is ready.",
            {"type": "certificate", "certificate_id": cert.certificate_id},
        )
    print(f"INFO:  [Certificate] {cert.certificate_no} issued (emailed={cert.emailed})", flush=True)


_worker_started = False


def start_certificate_worker() -> None:
    global _worker_started
    if _worker_started:
        return
    _worker_started = True

    def loop() -> None:
        time.sleep(15)  # let the server finish starting
        while True:
            try:
                process_due_certificates()
            except Exception as exc:
                print(f"WARNING: [Certificate] worker error: {type(exc).__name__}: {exc}", flush=True)
            time.sleep(POLL_SECONDS)

    threading.Thread(target=loop, daemon=True, name="certificate-worker").start()
    print(
        f"INFO:     Certificate worker active "
        f"(due {DELAY_MIN_MINUTES}-{DELAY_MAX_MINUTES} min after a donation)"
    )

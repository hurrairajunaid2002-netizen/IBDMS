from datetime import datetime
from html import escape as esc

from fastapi import APIRouter, Depends, HTTPException, Query, Request
from fastapi.responses import HTMLResponse, Response
from sqlalchemy.orm import Session

from config import settings as app_settings
from config.database import get_db
from controllers import certificate_service as svc
from controllers.certificate_pdf import pretty_date
from middleware.auth_guard import get_current_user
from models.certificate import DonationCertificate

router = APIRouter(prefix="/api/certificates", tags=["Certificates"])
public_router = APIRouter(tags=["Certificates"])


def _base(request: Request) -> str:
    """The address the caller reached us on (ngrok, LAN or localhost)."""
    if app_settings.NGROK_BASE_URL:
        return app_settings.NGROK_BASE_URL
    return str(request.base_url).rstrip("/")


def _get_cert(db: Session, certificate_id: int) -> DonationCertificate:
    cert = db.query(DonationCertificate).filter_by(certificate_id=certificate_id).first()
    if not cert:
        raise HTTPException(status_code=404, detail="Certificate not found.")
    return cert


def _pdf_response(cert: DonationCertificate) -> Response:
    return Response(
        content=svc.build_pdf(cert),
        media_type="application/pdf",
        headers={
            "Content-Disposition": f'inline; filename="IBDMS-Certificate-{cert.certificate_no}.pdf"',
            "Cache-Control": "private, max-age=300",
        },
    )


# ── GET /api/certificates/mine ────────────────────────────────────────────────

@router.get("/mine")
def my_certificates(
    request: Request,
    db: Session = Depends(get_db),
    current_user: dict = Depends(get_current_user),
):
    """The caller's certificates, newest first (ISSUED ones carry a download link)."""
    rows = (
        db.query(DonationCertificate)
        .filter(DonationCertificate.donor_user_id == current_user["user_id"])
        .order_by(DonationCertificate.donated_on.desc(), DonationCertificate.certificate_id.desc())
        .all()
    )
    base = _base(request)
    return {
        "certificates": [
            {
                "certificate_id": c.certificate_id,
                "donation_id": c.donation_id,
                "certificate_no": c.certificate_no,
                "donated_on": c.donated_on.isoformat(),
                "status": c.status,
                "issued_on": c.issued_on.isoformat() if c.issued_on else None,
                "emailed": bool(c.emailed),
                "due_at": c.send_at.isoformat() + "Z" if c.status == svc.PENDING else None,
                "download_url": svc.download_url(c, base) if c.status == svc.ISSUED else None,
            }
            for c in rows
        ]
    }


# ── GET /api/certificates/{id}/file ───────────────────────────────────────────

@router.get("/{certificate_id}/file")
def certificate_file(
    certificate_id: int,
    t: str = Query("", description="Access key from the certificate link."),
    db: Session = Depends(get_db),
):
    """The PDF. The key in `t` is what grants access, so links open in a browser tab."""
    cert = _get_cert(db, certificate_id)
    if not svc.token_ok(cert, t):
        raise HTTPException(status_code=403, detail="Invalid certificate link.")
    if cert.status != svc.ISSUED:
        raise HTTPException(status_code=409, detail="This certificate has not been issued yet.")
    return _pdf_response(cert)


# ── Public verification page (the QR code opens this) ─────────────────────────

def _mask(name: str) -> str:
    return " ".join(w[0] + "•" * (len(w) - 1) for w in name.split())


def _page(title: str, body: str, ok: bool) -> HTMLResponse:
    accent = "#2e7d32" if ok else "#b71c1c"
    return HTMLResponse(
        f"""<!DOCTYPE html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>IBDMS certificate verification</title></head>
<body style="margin:0;background:#f2ede7;font-family:'Segoe UI',Arial,sans-serif;color:#2a2a33;">
<div style="max-width:520px;margin:32px auto;background:#fff;border-top:6px solid {accent};
  box-shadow:0 2px 14px rgba(0,0,0,.08);padding:28px;">
<div style="letter-spacing:4px;font-weight:700;color:#9b0f1f;">IBDMS</div>
<h1 style="font-size:22px;margin:14px 0 6px;color:{accent};">{esc(title)}</h1>{body}
<p style="color:#888;font-size:12px;margin-top:26px;">Intelligent Blood Donation Management System</p>
</div></body></html>""",
        status_code=200 if ok else 404,
    )


@public_router.get("/verify/{certificate_no}", response_class=HTMLResponse)
def verify_certificate(
    certificate_no: str,
    t: str = Query(""),
    db: Session = Depends(get_db),
):
    cert = (
        db.query(DonationCertificate)
        .filter(DonationCertificate.certificate_no == certificate_no.strip().upper())
        .first()
    )
    if not cert or cert.status != svc.ISSUED:
        return _page("Certificate not found", "<p>No issued certificate matches this number.</p>", False)

    # Anyone can learn that a number is genuine; the full details need the key
    # printed in the certificate's QR code, so numbers cannot be enumerated.
    if svc.token_ok(cert, t):
        rows = [
            ("Presented to", cert.donor_name),
            ("Blood group", cert.blood_group or "-"),
            ("Donation date", pretty_date(cert.donated_on)),
            ("Date of issue", pretty_date(cert.issued_on or cert.donated_on)),
            ("Certificate no.", cert.certificate_no),
        ]
        link = (
            f'<p><a href="/api/certificates/{cert.certificate_id}/file?t={esc(t)}" '
            'style="color:#9b0f1f;font-weight:600;">Open the certificate (PDF)</a></p>'
        )
    else:
        rows = [
            ("Presented to", _mask(cert.donor_name)),
            ("Certificate no.", cert.certificate_no),
            ("Donation date", pretty_date(cert.donated_on)),
        ]
        link = (
            '<p style="color:#666;font-size:13px;">Scan the QR code on the certificate '
            "itself to see the full details.</p>"
        )
    table = "".join(
        f'<tr><td style="padding:8px 0;color:#777;width:40%;">{esc(k)}</td>'
        f'<td style="padding:8px 0;font-weight:600;">{esc(v)}</td></tr>'
        for k, v in rows
    )
    return _page(
        "Genuine IBDMS certificate",
        f'<p style="margin:0 0 14px;">This certificate was issued by IBDMS.</p>'
        f'<table style="width:100%;border-top:1px solid #eee;">{table}</table>{link}',
        True,
    )

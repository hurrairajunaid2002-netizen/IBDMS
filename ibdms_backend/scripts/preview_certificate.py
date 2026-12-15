"""
Writes a sample certificate and its email so you can look at them without
touching the database or sending anything.

Run from ibdms_backend:
    python scripts/preview_certificate.py                    # uses a sample donor
    python scripts/preview_certificate.py "Sara Khan" "O-"   # your own name / group

Output goes to ibdms_backend/certificate_preview/ (certificate.pdf, .png, email.html).
"""

import base64
import sys
from datetime import date
from pathlib import Path
from types import SimpleNamespace

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))

from controllers import certificate_service as svc  # noqa: E402
from controllers.certificate_pdf import render_certificate_png  # noqa: E402


def main() -> None:
    name = sys.argv[1] if len(sys.argv) > 1 else "Ahmed Raza Siddiqui"
    group = sys.argv[2] if len(sys.argv) > 2 else "B+"
    today = date.today()
    cert = SimpleNamespace(
        certificate_id=427,
        certificate_no=f"IBDMS-{today.year}-00427",
        donor_name=name,
        blood_group=group,
        donated_on=today,
        issued_on=today,
    )
    out = ROOT / "certificate_preview"
    out.mkdir(exist_ok=True)

    pdf = svc.build_pdf(cert)
    png = render_certificate_png(pdf, 1600)
    (out / "certificate.pdf").write_bytes(pdf)
    (out / "certificate.png").write_bytes(png)

    html = svc.build_email_html(
        cert,
        preview_cid="certpreview",
        logo_cid="ibdmslogo",
        link_download=svc.download_url(cert),
        link_verify=svc.verify_url(cert),
    )
    # A browser cannot resolve cid: images, so embed them for this preview only.
    def data_uri(raw: bytes) -> str:
        return "data:image/png;base64," + base64.b64encode(raw).decode()

    html = html.replace("cid:certpreview", data_uri(render_certificate_png(pdf, 1100)))
    html = html.replace("cid:ibdmslogo", data_uri(svc._logo_png()))
    (out / "email.html").write_text(html, encoding="utf-8")
    print(f"Wrote {out}/certificate.pdf, certificate.png and email.html")


if __name__ == "__main__":
    main()

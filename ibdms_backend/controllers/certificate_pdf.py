"""
Draws the IBDMS "Certificate of Appreciation" as a one-page A4 landscape PDF.

Everything is drawn in code (no template image), so any donor name, blood group
and date comes out sharp at any size.  Coordinates below are written in points
measured from the TOP-LEFT of the page, as in the design; `_y()` converts them.

Fonts (all SIL Open Font License) live in ibdms_backend/assets/fonts.
"""

from __future__ import annotations

import io
import math
from datetime import date
from pathlib import Path

import qrcode
from reportlab.lib.colors import Color, HexColor
from reportlab.pdfbase import pdfmetrics
from reportlab.pdfbase.ttfonts import TTFont
from reportlab.pdfgen import canvas

_ASSETS = Path(__file__).resolve().parent.parent / "assets"
_FONTS = _ASSETS / "fonts"
_LOGO = _ASSETS / "ibdms_logo.png"

PAGE_W, PAGE_H = 842.25, 595.5

# Palette taken from the approved design.
PANEL = HexColor("#7a0c15")
GOLD = HexColor("#c7a34d")
GOLD_DARK = HexColor("#9a7b2f")
CREAM = HexColor("#fefdf8")
RED = HexColor("#8e0e1b")
INK = HexColor("#2a2a33")
SLATE = HexColor("#5b6070")
BODY = HexColor("#3a3a44")

_FONT_FILES = {
    "Cormorant": "CormorantGaramond-Regular.ttf",
    "Cormorant-Medium": "CormorantGaramond-Medium.ttf",
    "Cormorant-SemiBold": "CormorantGaramond-SemiBold.ttf",
    "Cormorant-Bold": "CormorantGaramond-Bold.ttf",
    "Cormorant-Italic": "CormorantGaramond-Italic.ttf",
    "Montserrat-Medium": "Montserrat-Medium.ttf",
    "Montserrat-SemiBold": "Montserrat-SemiBold.ttf",
    "Montserrat-Bold": "Montserrat-Bold.ttf",
    "Pinyon": "PinyonScript-Regular.ttf",
}
_fonts_ready = False


def _register_fonts() -> None:
    global _fonts_ready
    if _fonts_ready:
        return
    for name, file in _FONT_FILES.items():
        pdfmetrics.registerFont(TTFont(name, str(_FONTS / file)))
    _fonts_ready = True


def _y(top: float) -> float:
    return PAGE_H - top


def pretty_date(d: date) -> str:
    """14 December 2026 (no zero padding, works on Windows too)."""
    return f"{d.day} {d:%B} {d.year}"


# ── text helpers ─────────────────────────────────────────────────────────────

def _width(text: str, font: str, size: float, spacing: float = 0.0) -> float:
    return pdfmetrics.stringWidth(text, font, size) + spacing * max(len(text) - 1, 0)


def _size_for_width(text: str, font: str, width: float) -> float:
    return width / pdfmetrics.stringWidth(text, font, 1)


def _text(c, x, top, text, font, size, color, spacing=0.0, align="l", alpha=1.0):
    """Draw text with optional letter-spacing; `top` is the baseline from the top."""
    w = _width(text, font, size, spacing)
    if align == "c":
        x -= w / 2
    elif align == "r":
        x -= w
    c.saveState()
    c.setFillColor(color)
    if alpha < 1:
        c.setFillAlpha(alpha)
    t = c.beginText(x, _y(top))
    t.setFont(font, size)
    t.setCharSpace(spacing)
    t.textOut(text)
    c.drawText(t)
    c.restoreState()


def _fit(text, font, size, max_width, min_size=14):
    """Largest size <= `size` that keeps `text` inside `max_width`."""
    w = pdfmetrics.stringWidth(text, font, size)
    if w <= max_width:
        return size
    return max(min_size, size * max_width / w)


def _has_glyphs(font: str, text: str) -> bool:
    face = pdfmetrics.getFont(font).face
    return all(ord(ch) in face.charToGlyph for ch in text)


# ── ornaments ────────────────────────────────────────────────────────────────

def _rosette(c, cx, cy, r_min, r_max, rings, lobes, amp, color, alpha, width):
    """Interlaced wavy rings (guilloche) centred at (cx, cy) in top-based coords."""
    c.saveState()
    c.setStrokeColor(color)
    c.setStrokeAlpha(alpha)
    c.setLineWidth(width)
    steps = 360
    for i in range(rings):
        base = r_min + (r_max - r_min) * i / max(rings - 1, 1)
        phase = i * (2 * math.pi / rings) * 3.1
        p = c.beginPath()
        for s in range(steps + 1):
            a = 2 * math.pi * s / steps
            rr = base + amp * math.sin(lobes * a + phase)
            x, y = cx + rr * math.cos(a), cy + rr * math.sin(a)
            (p.moveTo if s == 0 else p.lineTo)(x, _y(y))
        p.close()
        c.drawPath(p, stroke=1, fill=0)
    c.restoreState()


def _drop_path(c, cx, cy, scale=1.0):
    """Blood-drop outline; (cx, cy) is the middle of its bounding box (top coords)."""
    k = scale
    p = c.beginPath()

    def pt(dx, dy):
        return cx + dx * k, _y(cy + dy * k)

    p.moveTo(*pt(0, -19))
    p.curveTo(*pt(3, -9), *pt(12.5, -3), *pt(12.5, 5))
    p.curveTo(*pt(12.5, 13), *pt(6.8, 19), *pt(0, 19))
    p.curveTo(*pt(-6.8, 19), *pt(-12.5, 13), *pt(-12.5, 5))
    p.curveTo(*pt(-12.5, -3), *pt(-3, -9), *pt(0, -19))
    p.close()
    return p


def _gold_gradient_fill(c, path, x0, y0, x1, y1):
    c.saveState()
    c.clipPath(path, stroke=0, fill=0)
    c.linearGradient(x0, _y(y0), x1, _y(y1),
                     (HexColor("#f0d57a"), HexColor("#c9a43f"), HexColor("#a98425")),
                     (0, 0.5, 1), extend=True)
    c.restoreState()


def _draw_seal(c, cx, cy):
    """Gold rosette seal with ribbon tails, ring text and the blood-drop emblem."""
    # Ribbon tails (behind the seal).
    for sign in (-1, 1):
        p = c.beginPath()
        # Each tail leans outward; sign flips it for the right-hand one.
        pts = [(sign * 4, 40), (sign * 36, 40), (sign * 30, 90),
               (sign * 21, 80), (sign * 12, 92)]
        p.moveTo(cx + pts[0][0], _y(cy + pts[0][1]))
        for x, y in pts[1:]:
            p.lineTo(cx + x, _y(cy + y))
        p.close()
        _gold_gradient_fill(c, p, cx - 40, cy + 40, cx + 40, cy + 95)

    # Scalloped edge.
    teeth, r_out, r_in = 44, 61.0, 57.0
    p = c.beginPath()
    for i in range(teeth * 2):
        a = math.pi * i / teeth
        rr = r_out if i % 2 == 0 else r_in
        x, y = cx + rr * math.cos(a), cy + rr * math.sin(a)
        (p.moveTo if i == 0 else p.lineTo)(x, _y(y))
    p.close()
    _gold_gradient_fill(c, p, cx - 55, cy - 55, cx + 55, cy + 55)
    c.saveState()
    c.setStrokeColor(HexColor("#a98425"))
    c.setLineWidth(0.5)
    c.drawPath(p, stroke=1, fill=0)
    c.setStrokeColor(HexColor("#9a7424"))
    c.setLineWidth(0.7)
    c.circle(cx, _y(cy), 52.5, stroke=1, fill=0)
    c.restoreState()

    # Inner red disc with gold rim.
    c.saveState()
    c.setFillColor(HexColor("#9c0e1d"))
    c.setStrokeColor(HexColor("#e6c25c"))
    c.setLineWidth(1.3)
    c.circle(cx, _y(cy), 39.5, stroke=1, fill=1)
    c.setLineWidth(0.5)
    c.circle(cx, _y(cy), 37.0, stroke=1, fill=0)
    c.restoreState()

    # Text on the ring, reading clockwise from the lower left.
    ring = "IBDMS · CERTIFIED LIFE SAVER · 2026 ·"
    font, size, radius = "Montserrat-Bold", 5.6, 44.3
    sweep = math.radians(292)
    widths = [pdfmetrics.stringWidth(ch, font, size) for ch in ring]
    gap = (radius * sweep - sum(widths)) / (len(ring) - 1)
    angle = math.radians(207)  # math angle of the first character, y up
    c.saveState()
    c.setFillColor(HexColor("#5a0a10"))
    for ch, w in zip(ring, widths):
        mid = angle - (w / 2) / radius
        x, y = cx + radius * math.cos(mid), cy - radius * math.sin(mid)
        c.saveState()
        c.translate(x, _y(y))
        c.rotate(math.degrees(mid) - 90)
        c.setFont(font, size)
        c.drawCentredString(0, 0, ch)
        c.restoreState()
        angle -= (w + gap) / radius
    c.restoreState()

    # Emblem: white drop with a heartbeat line, "THANK YOU" beneath.
    c.saveState()
    c.setFillColor(HexColor("#ffffff"))
    c.drawPath(_drop_path(c, cx, cy - 4, 0.95), stroke=0, fill=1)
    c.setStrokeColor(HexColor("#9c0e1d"))
    c.setLineWidth(1.25)
    c.setLineJoin(1)
    beat = [(-9, 3), (-4.5, 3), (-2.8, -1), (0, 9), (2.6, 1), (4, 3), (9, 3)]
    q = c.beginPath()
    for i, (dx, dy) in enumerate(beat):
        (q.moveTo if i == 0 else q.lineTo)(cx + dx, _y(cy - 4 + dy))
    c.drawPath(q, stroke=1, fill=0)
    c.restoreState()
    _text(c, cx, cy + 27.5, "THANK YOU", "Montserrat-Bold", 5.4,
          HexColor("#f3dc92"), spacing=1.1, align="c")


def _draw_qr(c, data: str, x, top, size):
    qr = qrcode.QRCode(error_correction=qrcode.constants.ERROR_CORRECT_M,
                       box_size=1, border=0)
    qr.add_data(data)
    qr.make(fit=True)
    m = qr.get_matrix()
    n = len(m)
    cell = size / n
    c.saveState()
    c.setFillColor(HexColor("#20232e"))
    for r, row in enumerate(m):
        for col, on in enumerate(row):
            if on:
                # A hair of overlap stops viewers drawing seams between modules.
                c.rect(x + col * cell, _y(top + (r + 1) * cell),
                       cell + 0.15, cell + 0.15, stroke=0, fill=1)
    c.restoreState()


# ── the certificate ──────────────────────────────────────────────────────────

def render_certificate_pdf(
    *,
    donor_name: str,
    blood_group: str,
    donated_on: date,
    issued_on: date,
    certificate_no: str,
    verify_url: str,
) -> bytes:
    _register_fonts()
    buf = io.BytesIO()
    c = canvas.Canvas(buf, pagesize=(PAGE_W, PAGE_H))
    c.setTitle(f"IBDMS Certificate of Appreciation - {certificate_no}")
    c.setAuthor("IBDMS")
    c.setSubject("Certificate of Appreciation for voluntary blood donation")

    # Paper.
    c.setFillColor(CREAM)
    c.rect(0, 0, PAGE_W, PAGE_H, stroke=0, fill=1)

    # ── right-hand page ─────────────────────────────────────────────────────
    # Faint guilloche watermark, kept inside the frame.
    c.saveState()
    clip = c.beginPath()
    clip.rect(273, _y(577.5), 551, 560)
    c.clipPath(clip, stroke=0, fill=0)
    _rosette(c, 700, 300, 60, 215, rings=17, lobes=9, amp=13,
             color=RED, alpha=0.06, width=0.55)
    c.restoreState()

    c.saveState()
    c.setStrokeColor(HexColor("#b39440"))
    c.setLineWidth(1.0)
    c.rect(268.5, _y(582.2), 560.3, 568.9, stroke=1, fill=0)
    c.setStrokeColor(HexColor("#dcd2b0"))
    c.setLineWidth(0.6)
    c.rect(273.2, _y(577.5), 551.0, 559.5, stroke=1, fill=0)
    # Red corner brackets, top-right and bottom-right.
    c.setStrokeColor(HexColor("#9b0f1f"))
    c.setLineWidth(2.3)
    c.setLineCap(0)
    for top, sign in ((13.3, 1), (582.2, -1)):
        c.line(783.8, _y(top), 829.5, _y(top))
        c.line(829.4, _y(top), 829.4, _y(top + sign * 45.4))
    c.restoreState()

    # Eyebrow.
    c.saveState()
    c.setStrokeColor(GOLD_DARK)
    c.setLineWidth(1.1)
    c.line(313.5, _y(59), 346.5, _y(59))
    c.restoreState()
    _text(c, 357, 63.2, "AWARDED BY IBDMS", "Montserrat-SemiBold", 9.6, GOLD_DARK,
          spacing=3.4)

    # Title.
    size = _size_for_width("Certificate", "Cormorant-Bold", 259.5)
    _text(c, 311.5, 125.5, "Certificate", "Cormorant-Bold", size, RED)
    size = _size_for_width("of Appreciation", "Cormorant-Italic", 145.5)
    _text(c, 313, 161, "of Appreciation", "Cormorant-Italic", size, INK)

    _text(c, 313, 201.5, "THIS CERTIFICATE IS PROUDLY PRESENTED TO",
          "Montserrat-SemiBold", 8.4, SLATE, spacing=2.55)

    # Donor name: script face, shrunk for long names.
    name = " ".join((donor_name or "Valued Donor").split())
    face = "Pinyon" if _has_glyphs("Pinyon", name) else "Cormorant-Italic"
    if not _has_glyphs(face, name):
        # Scripts our fonts lack (e.g. Urdu) would print as empty boxes.
        name, face = "Valued Donor", "Pinyon"
    nsize = _fit(name, face, 44.4 if face == "Pinyon" else 40, 470)
    _text(c, 313, 248.8, name, face, nsize, INK)

    c.saveState()
    c.setStrokeColor(GOLD)
    c.setLineWidth(0.9)
    c.line(313.5, _y(274.6), 613.3, _y(274.6))
    c.setFillColor(HexColor("#8e0e1b"))
    c.drawPath(_drop_path(c, 624.8, 276.2, 0.27), stroke=0, fill=1)
    c.restoreState()

    # Body copy.
    lines = [
        "The Intelligent Blood Donation Management System gratefully recognises",
        "your voluntary blood donation. Your selfless gift can help save up to three",
        "lives \u2014 a quiet act of courage that keeps hope flowing for patients in our",
        "community.",
    ]
    bsize = _size_for_width(lines[0], "Cormorant", 411)
    for i, line in enumerate(lines):
        _text(c, 313, 311.8 + i * 21.4, line, "Cormorant", bsize, BODY)

    # Three facts, separated by hairlines.
    c.saveState()
    c.setStrokeColor(HexColor("#d8c78f"))
    c.setLineWidth(0.8)
    for x in (410.7, 568.5):
        c.line(x, _y(398), x, _y(434))
    c.restoreState()
    for x, label in ((313, "BLOOD GROUP"), (432, "DONATION DATE"), (590, "DATE OF ISSUE")):
        _text(c, x, 409, label, "Montserrat-SemiBold", 7.3, GOLD_DARK, spacing=1.75)
    _text(c, 313, 428.8, blood_group or "-", "Cormorant-Bold", 18.5, RED)
    for x, d in ((432, donated_on), (590, issued_on)):
        text = pretty_date(d)
        _text(c, x, 428.8, text, "Cormorant-Medium",
              _size_for_width("14 December 2026", "Cormorant-Medium", 115), INK)

    # Quotation and footer.
    quote = "\u201cWhoever saves one life, it is as if he has saved all of mankind.\u201d"
    qsize = _size_for_width(quote, "Cormorant-Italic", 273)
    _text(c, 313, 523.2, quote, "Cormorant-Italic", qsize, HexColor("#55555f"))
    _text(c, 313 + 273 + 4, 523.2, "\u2014 Al-M\u0101\u2019idah 5:32", "Cormorant",
          8.8, GOLD_DARK)
    c.saveState()
    c.setStrokeColor(HexColor("#e6dcc0"))
    c.setLineWidth(0.7)
    c.line(313, _y(536.8), 787, _y(536.8))
    c.restoreState()
    _text(c, 313, 556,
          "This is a system-generated certificate issued by IBDMS and does not "
          "require a signature.",
          "Montserrat-Medium", 6.9, HexColor("#8a8a92"))

    # ── left panel ──────────────────────────────────────────────────────────
    c.setFillColor(PANEL)
    c.rect(0, 0, 250, PAGE_H, stroke=0, fill=1)
    c.setFillColor(GOLD)
    c.rect(250, 0, 5.5, PAGE_H, stroke=0, fill=1)

    c.saveState()
    c.setStrokeColor(GOLD)
    c.setLineWidth(1.0)
    c.rect(13.5, _y(582), 223.5, 568.5, stroke=1, fill=0)
    c.setLineWidth(0.5)
    c.setStrokeAlpha(0.65)
    c.rect(18.5, _y(577), 213.5, 558.5, stroke=1, fill=0)
    c.restoreState()

    # Logo medallion.
    c.saveState()
    c.setStrokeColor(GOLD)
    c.setLineWidth(0.8)
    c.setStrokeAlpha(0.85)
    c.circle(122.5, _y(81), 41.5, stroke=1, fill=0)
    c.setStrokeAlpha(1)
    c.setFillColor(HexColor("#ffffff"))
    c.setStrokeColor(GOLD)
    c.setLineWidth(2.0)
    c.circle(122.5, _y(81), 36.5, stroke=1, fill=1)
    logo_h = 47.0
    logo_w = logo_h * 625 / 751
    c.drawImage(str(_LOGO), 122.5 - logo_w / 2, _y(81 + logo_h / 2 - 0.5),
                width=logo_w, height=logo_h, mask="auto")
    c.restoreState()

    natural = pdfmetrics.stringWidth("IBDMS", "Montserrat-Bold", 18)
    _text(c, 122.5, 148.5, "IBDMS", "Montserrat-Bold", 18, HexColor("#f4dc9c"),
          spacing=(87.5 - natural) / 4, align="c")
    for top, line in ((172.5, "INTELLIGENT BLOOD DONATION"), (184.5, "MANAGEMENT SYSTEM")):
        _text(c, 122.5, top, line, "Montserrat-Medium", 8.2, HexColor("#f6e8e4"),
              spacing=1.4, align="c")

    _rosette(c, 125, 327.5, 64, 104, rings=18, lobes=11, amp=7,
             color=HexColor("#c2606a"), alpha=0.38, width=0.35)
    _draw_seal(c, 125, 327.5)

    # Verification block.
    c.saveState()
    c.setFillColor(HexColor("#ffffff"))
    c.setStrokeColor(HexColor("#d9b95b"))
    c.setLineWidth(0.8)
    c.rect(30, _y(551.5), 57.5, 57.5, stroke=1, fill=1)
    c.restoreState()
    _draw_qr(c, verify_url, 34.2, 498.2, 49.1)

    _text(c, 98, 510.5, "CERTIFICATE NO.", "Montserrat-SemiBold", 7.2,
          HexColor("#e0be5e"), spacing=1.6)
    nsz = _fit(certificate_no, "Montserrat-Bold", 10.9, 132, min_size=7)
    _text(c, 98, 526.5, certificate_no, "Montserrat-Bold", nsz, HexColor("#ffffff"))
    _text(c, 98, 540.5, "Scan to verify authenticity", "Montserrat-Medium", 7.4,
          HexColor("#ffffff"), alpha=0.78)

    c.showPage()
    c.save()
    return buf.getvalue()


def render_certificate_png(pdf_bytes: bytes, width_px: int = 1100) -> bytes | None:
    """Preview image for the email; None if the optional renderer is missing."""
    try:
        import pypdfium2 as pdfium
    except ImportError:
        return None
    pdf = pdfium.PdfDocument(pdf_bytes)
    page = pdf[0]
    image = page.render(scale=width_px / page.get_width()).to_pil().convert("RGB")
    out = io.BytesIO()
    image.save(out, format="PNG", optimize=True)
    return out.getvalue()

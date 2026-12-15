"""
IBDMS Backend — FastAPI Application Entry Point  v4.1
======================================================
Startup order:
  1. Load .env (config.settings — must run before other config reads).
  2. Create all DB tables (create_all).
  3. Run idempotent ALTER TABLE column migrations.
  ...
"""

# ── Force UTF-8 console output ────────────────────────────────────────────────
# Windows consoles default to cp1252, which raises UnicodeEncodeError on the
# arrow/check glyphs used in debug prints (and killed the escalation worker
# thread). Reconfigure to UTF-8 so logging can never crash a worker.
import sys as _sys

for _stream in (_sys.stdout, _sys.stderr):
    try:
        _stream.reconfigure(encoding="utf-8", errors="replace")
    except Exception:
        pass

# ── Load environment FIRST ────────────────────────────────────────────────────
from config import settings as app_settings  # noqa: E402, F401 — triggers load_dotenv

import os
import socket
import threading
import time

from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware
from sqlalchemy import text

from config.database import Base, engine, SessionLocal
from models import (  # noqa: F401
    User,
    DonorProfile,
    RecipientProfile,
    BloodRequest,
    DonorMatchResponse,
    DonorDonationHistory,
    RecipientReceiptHistory,
    ChatConversation,
    ChatMessage,
    DonationCertificate,
)
from routes import (
    auth_routes,
    blood_routes,
    alerts_routes,
    chatbot_routes,
    donor_routes,
    admin_routes,
    ws_routes,
    recipient_routes,
    certificate_routes,
)
from controllers.search_engine import start_escalation_worker
from controllers.certificate_service import start_certificate_worker
from controllers.notification_controller import init_notifications
from controllers.ws_hub import hub
import sys

# Debug logs contain symbols a redirected Windows console cannot encode; without
# this a log line could fail the request that printed it.
for _stream in (sys.stdout, sys.stderr):
    if hasattr(_stream, "reconfigure"):
        _stream.reconfigure(errors="replace")

Base.metadata.create_all(bind=engine)

app = FastAPI(
    title="Intelligent Blood Donation Management System (IBDMS)",
    description=(
        "Multi-tier FastAPI backend — Universal auth (Google + password) · "
        "dual-role entity capability · time-staged Haversine radius escalation · "
        "RAG-style AI chatbot · FCM + SMTP notifications · "
        "LAN UDP autodiscovery."
    ),
    version="4.1.0",
)

app.add_middleware(
    CORSMiddleware,
    allow_origins=app_settings.cors_origins(),
    allow_origin_regex=app_settings.cors_origin_regex(),
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
    expose_headers=["*"],
)

app.include_router(auth_routes.router)
app.include_router(blood_routes.router)
app.include_router(alerts_routes.router)
app.include_router(chatbot_routes.router)
app.include_router(donor_routes.router)
app.include_router(admin_routes.router)
app.include_router(recipient_routes.router)
app.include_router(ws_routes.router)
app.include_router(certificate_routes.router)
app.include_router(certificate_routes.public_router)


# ── Idempotent DB column migrations ──────────────────────────────────────────

def _run_column_migrations() -> None:
    """
    Adds new columns introduced in v2.0 and v3.0 without touching existing rows.
    Each ALTER TABLE is wrapped individually; duplicate-column errors are silently
    ignored, making this safe on every cold start.
    """
    migrations = [
        # v2.0 — Escalation state on blood_requests
        "ALTER TABLE blood_requests ADD COLUMN current_radius_km FLOAT NOT NULL DEFAULT 5.0",
        "ALTER TABLE blood_requests ADD COLUMN search_updated_at DATETIME NULL",
        "ALTER TABLE blood_requests ADD COLUMN matched_count INT NOT NULL DEFAULT 0",
        "ALTER TABLE blood_requests ADD COLUMN closed_at DATETIME NULL",
        (
            "ALTER TABLE blood_requests MODIFY COLUMN status "
            "ENUM('Pending','Fulfilled','Cancelled','Unfulfilled','Expired') "
            "NOT NULL DEFAULT 'Pending'"
        ),
        # v3.0 — Universal user profile columns
        "ALTER TABLE users ADD COLUMN blood_group VARCHAR(5) NULL",
        # v4.6 — biological sex for sex-specific eligibility questions
        "ALTER TABLE users ADD COLUMN gender ENUM('Male','Female') NULL",
        "ALTER TABLE users ADD COLUMN google_id VARCHAR(128) NULL",
        "ALTER TABLE users ADD COLUMN fcm_token VARCHAR(512) NULL",
        # Google-only accounts have no password; allow NULL in existing DBs.
        "ALTER TABLE users MODIFY password_hash VARCHAR(255) NULL",
        # Unique index on google_id (fails silently if already exists)
        "CREATE UNIQUE INDEX idx_users_google_id ON users (google_id)",
        # v3.1 — Explicit onboarding role selection (no default Donor)
        (
            "ALTER TABLE users MODIFY COLUMN role "
            "ENUM('Donor','Recipient','Administrator','Unassigned') "
            "NOT NULL DEFAULT 'Unassigned'"
        ),
        # v4.0 — consent pipeline; ensure radius default stays 5 km
        "ALTER TABLE blood_requests MODIFY COLUMN current_radius_km FLOAT NOT NULL DEFAULT 5.0",
        # v4.1 — match decision states (FOUND / ACCEPTED / CONTINUED_SEARCH)
        (
            "ALTER TABLE donor_match_responses MODIFY COLUMN status "
            "ENUM('PENDING','FOUND','ACCEPTED','CONTINUED_SEARCH','REJECTED','COMPLETED','EXPIRED') "
            "NOT NULL DEFAULT 'FOUND'"
        ),
        "UPDATE donor_match_responses SET status='FOUND' WHERE status='PENDING'",
        (
            "ALTER TABLE donor_match_responses MODIFY COLUMN status "
            "ENUM('FOUND','ACCEPTED','CONTINUED_SEARCH','REJECTED','COMPLETED','EXPIRED') "
            "NOT NULL DEFAULT 'FOUND'"
        ),
        # v4.2 — donor consent: invitations carry a deadline and can EXPIRE
        (
            "ALTER TABLE donor_match_responses MODIFY COLUMN status "
            "ENUM('FOUND','ACCEPTED','CONTINUED_SEARCH','REJECTED','COMPLETED','EXPIRED') "
            "NOT NULL DEFAULT 'FOUND'"
        ),
        "ALTER TABLE donor_match_responses ADD COLUMN expires_at DATETIME NULL",
        # v4.4 — donation hand-off code (recipient holds it, donor enters it to confirm)
        "ALTER TABLE donor_match_responses ADD COLUMN donation_code VARCHAR(10) NULL",
        # Legacy recipient-side backups become normal invitations with a fresh deadline.
        "UPDATE donor_match_responses SET status='FOUND' WHERE status='CONTINUED_SEARCH'",
        (
            "UPDATE donor_match_responses SET expires_at = UTC_TIMESTAMP() + INTERVAL 5 MINUTE "
            "WHERE status='FOUND' AND expires_at IS NULL"
        ),
        # v4.3 — recipient-chosen meeting blood bank
        "ALTER TABLE blood_requests ADD COLUMN meeting_bank_name VARCHAR(200) NULL",
        "ALTER TABLE blood_requests ADD COLUMN meeting_bank_lat DECIMAL(10,8) NULL",
        "ALTER TABLE blood_requests ADD COLUMN meeting_bank_lon DECIMAL(11,8) NULL",
        # v4.5 — recipient live location while a request is active
        "ALTER TABLE blood_requests ADD COLUMN recipient_live_lat DECIMAL(10,8) NULL",
        "ALTER TABLE blood_requests ADD COLUMN recipient_live_lon DECIMAL(11,8) NULL",
        "ALTER TABLE blood_requests ADD COLUMN recipient_loc_updated_at DATETIME NULL",
        # v4.7 - medical screening date and ID-verified date of birth
        "ALTER TABLE donor_profiles ADD COLUMN screened_on DATE NULL",
        "ALTER TABLE donor_profiles ADD COLUMN dob_verified TINYINT(1) NOT NULL DEFAULT 0",
        # v4.8 - Donor Trust Factor. Existing donations are treated as
        # code-verified (the only confirmation flow the app used).
        "ALTER TABLE donor_donation_history ADD COLUMN verified_via VARCHAR(12) NOT NULL DEFAULT 'CODE'",
        "ALTER TABLE donor_donation_history ADD COLUMN trust_score_after INT NULL",
    ]
    with engine.connect() as conn:
        for sql in migrations:
            try:
                conn.execute(text(sql))
                conn.commit()
            except Exception as exc:
                conn.rollback()
                msg = str(exc).lower()
                if not any(k in msg for k in ("duplicate", "already exists")):
                    print(f"WARNING:  Migration skipped: {sql[:70]}... -> {exc}")
    print("INFO:     DB migration check complete.")


def _migrate_recipient_split() -> None:
    """
    One-time normalisation: move requester identity out of blood_requests.recipient_user_id
    into recipient_profiles, and point blood_requests.recipient_id at it.
    Safe to run on every start; does nothing once recipient_user_id is gone.
    """
    from sqlalchemy import inspect

    cols = {c["name"] for c in inspect(engine).get_columns("blood_requests")}
    if "recipient_user_id" not in cols:
        return

    with engine.begin() as conn:
        conn.execute(text(
            "INSERT IGNORE INTO recipient_profiles (user_id) "
            "SELECT DISTINCT recipient_user_id FROM blood_requests"
        ))
        conn.execute(text(
            "INSERT IGNORE INTO recipient_profiles (user_id) "
            "SELECT user_id FROM users WHERE role = 'Recipient'"
        ))
        if "recipient_id" not in cols:
            conn.execute(text("ALTER TABLE blood_requests ADD COLUMN recipient_id INT NULL"))
        conn.execute(text(
            "UPDATE blood_requests b JOIN recipient_profiles r ON r.user_id = b.recipient_user_id "
            "SET b.recipient_id = r.recipient_id WHERE b.recipient_id IS NULL"
        ))
        conn.execute(text("ALTER TABLE blood_requests MODIFY recipient_id INT NOT NULL"))
        conn.execute(text(
            "ALTER TABLE blood_requests ADD CONSTRAINT fk_requests_recipient "
            "FOREIGN KEY (recipient_id) REFERENCES recipient_profiles (recipient_id) ON DELETE CASCADE"
        ))
        old_fks = conn.execute(text(
            "SELECT CONSTRAINT_NAME FROM information_schema.KEY_COLUMN_USAGE "
            "WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'blood_requests' "
            "AND COLUMN_NAME = 'recipient_user_id' AND REFERENCED_TABLE_NAME IS NOT NULL"
        )).fetchall()
        for (name,) in old_fks:
            conn.execute(text(f"ALTER TABLE blood_requests DROP FOREIGN KEY `{name}`"))
        conn.execute(text("ALTER TABLE blood_requests DROP COLUMN recipient_user_id"))
    print("INFO:     recipient_profiles split migration complete.")


def _migrate_blood_group_dedupe() -> None:
    """
    Normalisation: blood_group is stored once, on users. donor_profiles.blood_group
    was a duplicate that could drift out of sync. Where the two disagree, the donor
    value wins (it is the one matching actually used); then the column is dropped.
    Safe to run on every start; does nothing once the column is gone.
    """
    from sqlalchemy import inspect

    insp = inspect(engine)
    if "blood_group" not in {c["name"] for c in insp.get_columns("donor_profiles")}:
        return

    with engine.begin() as conn:
        conn.execute(text(
            "UPDATE users u JOIN donor_profiles d ON d.user_id = u.user_id "
            "SET u.blood_group = d.blood_group "
            "WHERE d.blood_group IS NOT NULL AND (u.blood_group IS NULL OR u.blood_group <> d.blood_group)"
        ))
        conn.execute(text("ALTER TABLE donor_profiles DROP COLUMN blood_group"))
    try:
        with engine.begin() as conn:
            conn.execute(text("CREATE INDEX ix_users_blood_group ON users (blood_group)"))
    except Exception:
        pass  # index already exists
    print("INFO:     donor_profiles.blood_group de-duplicated into users.blood_group.")


def _migrate_donation_history() -> None:
    """
    Normalisation: donation facts live in donor_donation_history /
    recipient_receipt_history. donor_profiles.last_donation_date and
    lifetime_donations were stored copies of those facts, so they are
    back-filled into history and dropped (now derived on read).
    Safe to run on every start; does nothing once the columns are gone.
    """
    from sqlalchemy import inspect

    cols = {c["name"] for c in inspect(engine).get_columns("donor_profiles")}
    if "last_donation_date" not in cols and "lifetime_donations" not in cols:
        return

    with engine.begin() as conn:
        # 1. Completed matches -> both histories (match_id is UNIQUE, so re-runs are no-ops).
        conn.execute(text(
            "INSERT IGNORE INTO donor_donation_history (donor_id, match_id, request_id, donated_on, units) "
            "SELECT d.donor_id, m.match_id, m.request_id, DATE(m.updated_at), 1 "
            "FROM donor_match_responses m JOIN donor_profiles d ON d.user_id = m.donor_user_id "
            "WHERE m.status = 'COMPLETED'"
        ))
        conn.execute(text(
            "INSERT IGNORE INTO recipient_receipt_history (recipient_id, match_id, request_id, received_on, units) "
            "SELECT r.recipient_id, m.match_id, m.request_id, DATE(m.updated_at), 1 "
            "FROM donor_match_responses m JOIN blood_requests r ON r.request_id = m.request_id "
            "WHERE m.status = 'COMPLETED'"
        ))
        # 2. Donors with a stored last donation but no history row yet.
        if "last_donation_date" in cols:
            units_expr = "GREATEST(1, lifetime_donations)" if "lifetime_donations" in cols else "1"
            conn.execute(text(
                "INSERT INTO donor_donation_history (donor_id, donated_on, units) "
                f"SELECT donor_id, last_donation_date, {units_expr} FROM donor_profiles d "
                "WHERE last_donation_date IS NOT NULL "
                "AND NOT EXISTS (SELECT 1 FROM donor_donation_history h WHERE h.donor_id = d.donor_id)"
            ))
            conn.execute(text("ALTER TABLE donor_profiles DROP COLUMN last_donation_date"))
        if "lifetime_donations" in cols:
            conn.execute(text("ALTER TABLE donor_profiles DROP COLUMN lifetime_donations"))
    print("INFO:     donation history split migration complete.")


# ── Admin account seeding ─────────────────────────────────────────────────────

def _seed_admin() -> None:
    """
    Ensures the administrator accounts configured in .env exist and can log in.
    Credentials come only from the environment (never from source code):
      ADMIN_EMAIL / ADMIN_PASSWORD            primary administrator
      EVAL_ADMIN_EMAIL / EVAL_ADMIN_PASSWORD  optional second account (demo / evaluation)
    """
    from models.user import User
    from passlib.context import CryptContext

    accounts = [
        (os.getenv("ADMIN_EMAIL"), os.getenv("ADMIN_PASSWORD"), "System Administrator"),
        (os.getenv("EVAL_ADMIN_EMAIL"), os.getenv("EVAL_ADMIN_PASSWORD"), "Master Administrator"),
    ]
    accounts = [(e.strip().lower(), p, n) for e, p, n in accounts if e and p]
    if not accounts:
        print("WARNING:  No admin credentials in .env (ADMIN_EMAIL / ADMIN_PASSWORD) — no admin seeded.")
        return

    pwd_ctx = CryptContext(schemes=["bcrypt"], deprecated="auto")
    db = SessionLocal()
    try:
        for email, password, name in accounts:
            user = db.query(User).filter(User.email == email).first()
            if user:
                user.role = "Administrator"
                # Re-hash only when the stored hash no longer matches .env.
                if not user.password_hash or not pwd_ctx.verify(password, user.password_hash):
                    user.password_hash = pwd_ctx.hash(password)
            else:
                db.add(
                    User(
                        full_name=name,
                        email=email,
                        password_hash=pwd_ctx.hash(password),
                        role="Administrator",
                        phone_number="+92-300-0000000",
                        blood_group="O+",
                    )
                )
        db.commit()
        print("INFO:     Admin accounts ready: " + ", ".join(e for e, _, _ in accounts))
    finally:
        db.close()


# ── UDP LAN Autodiscovery Broadcaster ────────────────────────────────────────

def _udp_broadcaster() -> None:
    try:
        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM, socket.IPPROTO_UDP)
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        sock.settimeout(0.5)
        payload = f"IBDMS_SERVER:{app_settings.PORT}".encode()
        while True:
            try:
                sock.sendto(payload, ("<broadcast>", 5001))
            except Exception:
                pass
            time.sleep(3)
    except Exception as exc:
        print(f"WARNING:  UDP broadcaster stopped: {exc}")


def _backfill_trust_snapshots() -> None:
    """Idempotent: fill trust_score_after on history rows that predate the feature."""
    from config.database import SessionLocal
    from controllers.trust_service import backfill_snapshots

    db = SessionLocal()
    try:
        updated = backfill_snapshots(db)
        db.commit()
        if updated:
            print(f"INFO:     Trust Factor snapshots backfilled for {updated} donation(s).")
    except Exception as exc:
        db.rollback()
        print(f"WARNING:  Trust snapshot backfill skipped: {exc}")
    finally:
        db.close()


# ── Application startup ───────────────────────────────────────────────────────

@app.on_event("startup")
async def on_startup() -> None:
    _run_column_migrations()
    _migrate_recipient_split()
    _migrate_blood_group_dedupe()
    _migrate_donation_history()
    _backfill_trust_snapshots()
    _seed_admin()
    start_escalation_worker()
    start_certificate_worker()
    init_notifications()
    await hub.start_drainer()

    t = threading.Thread(target=_udp_broadcaster, daemon=True, name="udp-broadcaster")
    t.start()

    def _warm_rag_index() -> None:
        from controllers import rag_engine
        rag_engine.retrieve("warmup")
        print("INFO:     RAG knowledge index warmed up")

    threading.Thread(target=_warm_rag_index, daemon=True, name="rag-warmup").start()
    print("INFO:     UDP autodiscovery broadcaster active on LAN:5001")
    print(f"INFO:     Public base URL: {app_settings.get_public_base_url()}")
    print(f"INFO:     Google OAuth redirect: {app_settings.google_oauth_redirect_uri()}")
    print(f"INFO:     Google Web redirect: {app_settings.google_web_redirect_uri()}")


# ── Health check ─────────────────────────────────────────────────────────────

@app.get("/")
def health_check():
    return {
        "status": "Operational",
        "system": "IBDMS Backend v4.1",
        "public_base_url": app_settings.get_public_base_url(),
        "port": app_settings.PORT,
        "google_oauth_redirect": app_settings.google_oauth_redirect_uri(),
        "google_web_redirect": app_settings.google_web_redirect_uri(),
        "features": [
            "Universal auth — password + Google Sign-In",
            "Forgot Password OTP via SMTP",
            "Dual-role entity (request blood + donate)",
            "Haversine matching with bbox pre-filter (5 → 50 km in +5 km steps)",
            "Donor-consent gate (FOUND → donor ACCEPTS → contact reveal)",
            "JWT-scoped self-alert prevention",
            "Async SMTP + FCM via BackgroundTasks",
            "In-app alert polling feed",
            "60-day donor deferral lockout",
            "RAG AI chatbot (embeddings + Groq LLM, offline fallback)",
            "Admin management panel",
            "LAN UDP autodiscovery",
            "CORS enabled for mobile + web clients",
        ],
        "endpoints": [
            "POST /api/auth/register",
            "POST /api/auth/login",
            "GET  /api/auth/oauth-config",
            "POST /api/auth/google",
            "PUT  /api/auth/complete-profile",
            "PATCH /api/auth/select-role",
            "POST /api/auth/forgot-password",
            "POST /api/auth/reset-password",
            "PUT  /api/auth/fcm-token",
            "POST /api/requests/create",
            "GET  /api/requests/{id}/status",
            "POST /api/requests/{id}/cancel",
            "GET  /api/requests/nearby",
            "GET  /api/alerts/feed",
            "POST /api/alerts/matches/{id}/connect",
            "POST /api/alerts/matches/{id}/accept",
            "POST /api/alerts/matches/{id}/reject",
            "POST /api/alerts/matches/{id}/complete",
            "GET  /api/alerts/matches/{id}",
            "GET  /api/donor/profile",
            "GET  /api/donor/cooldown",
            "GET  /api/donor/history",
            "GET  /api/recipient/history",
            "POST /api/donor/enroll",
            "PUT  /api/donor/availability",
            "POST /api/chatbot/message  ← RAG endpoint",
            "GET  /api/chatbot/query",
            "POST /api/admin/login",
            "GET  /api/admin/analytics/blood-stock",
            "GET  /api/admin/analytics/timeline",
            "GET  /api/admin/analytics/heatmap",
            "GET  /api/admin/donors",
            "GET  /api/admin/requests",
            "GET  /api/admin/users",
            "PUT  /api/admin/users/{id}/override",
            "GET  /api/admin/requests/unfulfilled",
            "PUT  /api/admin/requests/{id}/override",
        ],
    }


# ── Optional: serve the Flutter web build at /app (one tunnel for API + site) ─
# Build with:  flutter build web --release --base-href /app/
from pathlib import Path as _Path
from fastapi.staticfiles import StaticFiles

_WEB_BUILD = _Path(__file__).resolve().parent.parent / "ibdms_frontend" / "build" / "web"
if (_WEB_BUILD / "index.html").exists():
    app.mount("/app", StaticFiles(directory=_WEB_BUILD, html=True), name="web")


if __name__ == "__main__":
    import uvicorn

    uvicorn.run(
        "main:app",
        host="0.0.0.0",
        port=app_settings.PORT,
        reload=True,
    )

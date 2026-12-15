"""Run from ibdms_backend:  python -m unittest tests.test_certificate -v"""
import unittest
from datetime import date, datetime, timedelta
from unittest import mock

from fastapi import FastAPI
from fastapi.testclient import TestClient
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker
from sqlalchemy.pool import StaticPool

from config.database import Base, get_db
import models.user, models.donor, models.request, models.match, models.history  # noqa: F401,E401
import models.certificate  # noqa: F401
from models.certificate import DonationCertificate
from models.donor import DonorProfile
from models.history import DonorDonationHistory
from models.user import User
from controllers import certificate_service as svc
from controllers.certificate_pdf import render_certificate_pdf
from routes import certificate_routes


class CertificateTests(unittest.TestCase):
    def setUp(self):
        # The real delay comes from .env (3 minutes while testing); pin 8-9 hours.
        for name, minutes in (("DELAY_MIN_MINUTES", 480), ("DELAY_MAX_MINUTES", 540)):
            patcher = mock.patch.object(svc, name, minutes)
            patcher.start()
            self.addCleanup(patcher.stop)
        self.engine = create_engine(
            "sqlite://", poolclass=StaticPool, connect_args={"check_same_thread": False}
        )
        Base.metadata.create_all(self.engine)
        self.Session = sessionmaker(bind=self.engine, autoflush=False)
        self.db = self.Session()
        self.user = User(full_name="Ahmed Raza Siddiqui", email="donor@gmail.com",
                         password_hash="x", role="Donor", phone_number="03001234567",
                         blood_group="B+")
        self.db.add(self.user)
        self.db.flush()
        self.donor = DonorProfile(user_id=self.user.user_id, gps_latitude=24.8,
                                  gps_longitude=67.0, weight_kg=70,
                                  dob=date(1999, 1, 1), haemoglobin_level=14)
        self.db.add(self.donor)
        self.db.flush()
        self.donation = DonorDonationHistory(donor_id=self.donor.donor_id,
                                             donated_on=date.today(), units=1)
        self.db.add(self.donation)
        self.db.flush()

    def tearDown(self):
        self.db.close()

    def _schedule(self):
        svc.schedule_certificate(self.db, self.donation, self.user.user_id)
        self.db.commit()
        return self.db.query(DonationCertificate).one()

    # ── scheduling ──
    def test_certificate_is_due_8_to_9_hours_later_with_a_number(self):
        cert = self._schedule()
        wait = cert.send_at - datetime.utcnow()
        self.assertGreater(wait, timedelta(hours=7, minutes=58))
        self.assertLess(wait, timedelta(hours=9, minutes=2))
        self.assertEqual(cert.status, "PENDING")
        self.assertEqual(cert.certificate_no,
                         f"IBDMS-{date.today().year}-{cert.certificate_id:05d}")
        self.assertEqual((cert.donor_name, cert.blood_group),
                         ("Ahmed Raza Siddiqui", "B+"))

    def test_scheduling_twice_makes_one_certificate(self):
        self._schedule()
        svc.schedule_certificate(self.db, self.donation, self.user.user_id)
        self.db.commit()
        self.assertEqual(self.db.query(DonationCertificate).count(), 1)

    # ── issuing ──
    def _worker(self, email_ok=True):
        patches = [
            mock.patch.object(svc, "SessionLocal", self.Session),
            mock.patch.object(svc, "_smtp_configured", return_value=True),
            mock.patch.object(svc, "send_certificate_email", return_value=email_ok),
            mock.patch.object(svc, "send_fcm_push"),
        ]
        for p in patches:
            p.start()
            self.addCleanup(p.stop)

    def test_not_due_yet_is_left_alone(self):
        self._schedule()
        self._worker()
        self.assertEqual(svc.process_due_certificates(), 0)
        self.assertEqual(self.db.query(DonationCertificate).one().status, "PENDING")

    def test_due_certificate_is_issued_and_emailed_once(self):
        cert = self._schedule()
        cert.send_at = datetime.utcnow() - timedelta(minutes=1)
        self.db.commit()
        self._worker()
        self.assertEqual(svc.process_due_certificates(), 1)
        self.db.expire_all()
        cert = self.db.query(DonationCertificate).one()
        self.assertEqual((cert.status, cert.emailed, cert.issued_on),
                         ("ISSUED", True, date.today()))
        self.assertEqual(svc.process_due_certificates(), 0)  # never sent twice

    def test_failed_email_is_retried_later_but_certificate_is_still_issued(self):
        cert = self._schedule()
        cert.send_at = datetime.utcnow() - timedelta(minutes=1)
        self.db.commit()
        self._worker(email_ok=False)
        svc.process_due_certificates()
        self.db.expire_all()
        cert = self.db.query(DonationCertificate).one()
        self.assertEqual((cert.status, cert.emailed, cert.attempts), ("ISSUED", False, 1))
        self.assertGreater(cert.send_at, datetime.utcnow())  # retry is in the future

    def test_demo_addresses_are_issued_in_the_app_but_never_emailed(self):
        self.assertTrue(all(svc.is_undeliverable(e) for e in
                            ("a.demo@example.com", "x@example.org", "y@foo.test", "", None)))
        self.assertFalse(svc.is_undeliverable("real@gmail.com"))
        self.user.email = "ali.demo@example.com"
        cert = self._schedule()
        cert.send_at = datetime.utcnow() - timedelta(minutes=1)
        self.db.commit()
        self._worker()
        svc.process_due_certificates()
        self.db.expire_all()
        cert = self.db.query(DonationCertificate).one()
        self.assertEqual((cert.status, cert.emailed), ("ISSUED", False))
        svc.send_certificate_email.assert_not_called()

    # ── pdf ──
    def test_pdf_renders_for_short_long_and_non_latin_names(self):
        for name in ("Ali", "Muhammad Abdul Rehman Bin Abdul Qadir Siddiqui Al-Hashmi",
                     "علی احمد"):
            pdf = render_certificate_pdf(
                donor_name=name, blood_group="AB-", donated_on=date(2026, 12, 14),
                issued_on=date(2026, 12, 14), certificate_no="IBDMS-2026-00427",
                verify_url="https://ibdms.app/verify/IBDMS-2026-00427?t=abc")
            self.assertTrue(pdf.startswith(b"%PDF"))
            self.assertGreater(len(pdf), 20_000)

    # ── links ──
    def test_token_only_matches_its_own_certificate(self):
        cert = self._schedule()
        token = svc.make_token(cert)
        self.assertTrue(svc.token_ok(cert, token))
        self.assertFalse(svc.token_ok(cert, token[:-1] + ("0" if token[-1] != "0" else "1")))
        self.assertFalse(svc.token_ok(cert, ""))
        self.assertFalse(svc.token_ok(cert, None))

    # ── routes ──
    def _client(self):
        app = FastAPI()
        app.include_router(certificate_routes.router)
        app.include_router(certificate_routes.public_router)
        app.dependency_overrides[get_db] = lambda: self.Session()
        return TestClient(app)

    def test_pdf_download_needs_the_key_and_an_issued_certificate(self):
        cert = self._schedule()
        client = self._client()
        url = f"/api/certificates/{cert.certificate_id}/file"
        token = svc.make_token(cert)
        self.assertEqual(client.get(url, params={"t": token}).status_code, 409)  # pending
        cert.status, cert.issued_on = "ISSUED", date.today()
        self.db.commit()
        self.assertEqual(client.get(url, params={"t": "wrong"}).status_code, 403)
        ok = client.get(url, params={"t": token})
        self.assertEqual(ok.status_code, 200)
        self.assertEqual(ok.headers["content-type"], "application/pdf")
        self.assertTrue(ok.content.startswith(b"%PDF"))

    def test_verify_page_hides_the_name_without_the_qr_key(self):
        cert = self._schedule()
        cert.status, cert.issued_on = "ISSUED", date.today()
        self.db.commit()
        client = self._client()
        masked = client.get(f"/verify/{cert.certificate_no}")
        self.assertEqual(masked.status_code, 200)
        self.assertNotIn("Ahmed", masked.text)
        self.assertIn("Genuine IBDMS certificate", masked.text)
        full = client.get(f"/verify/{cert.certificate_no}", params={"t": svc.make_token(cert)})
        self.assertIn("Ahmed Raza Siddiqui", full.text)
        self.assertEqual(client.get("/verify/IBDMS-2026-99999").status_code, 404)


if __name__ == "__main__":
    unittest.main()

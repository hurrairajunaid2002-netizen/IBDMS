"""Run from ibdms_backend:  python -m unittest tests.test_alert_all_groups -v"""
import unittest
from datetime import date, datetime, timedelta
from unittest import mock

from fastapi import BackgroundTasks, HTTPException
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker

from config.database import Base
import models.user, models.donor, models.request, models.match, models.history  # noqa: F401,E401
from models.donor import DonorProfile
from models.match import DonorMatchResponse
from models.request import BloodRequest
from models.user import User
from controllers import search_engine
from controllers.matching_engine import process_matching_pipeline, withdraw_donor_matches
from controllers.matching_service import find_nearby_requests_for_donor, sync_match_records
from controllers.recipient_service import get_or_create_recipient
from routes.alerts_routes import donor_accept_match, get_alert_feed, verify_donation
from routes.recipient_routes import recipient_history
from schemas.match_schema import VerifyDonationSchema

LAT, LON = 24.9, 67.0
GROUPS = ("A+", "A-", "B+", "B-", "AB+", "AB-", "O+", "O-")


class AlertsReachEveryBloodGroup(unittest.TestCase):
    def setUp(self):
        self.engine = create_engine("sqlite://")
        Base.metadata.create_all(self.engine)
        self.sessions = sessionmaker(bind=self.engine)
        self.db = self.sessions()
        self.donors = {g: self._donor(g) for g in GROUPS}
        patient = self._user("patient", "A-")
        self.req = BloodRequest(
            recipient_id=get_or_create_recipient(self.db, patient).recipient_id,
            blood_group_needed="A-", units_required=1, urgency_level="Critical",
            request_latitude=LAT, request_longitude=LON,
            status="Pending", current_radius_km=5.0,
        )
        self.db.add(self.req)
        self.db.commit()
        self.patient = patient

    def tearDown(self):
        self.db.close()
        self.engine.dispose()

    def _user(self, name, group):
        u = User(full_name=name, email=f"{name}@example.com", phone_number=name,
                 blood_group=group)
        self.db.add(u)
        self.db.flush()
        return u.user_id

    def _donor(self, group):
        uid = self._user(f"donor{group}", group)
        self.db.add(DonorProfile(
            user_id=uid, gps_latitude=LAT, gps_longitude=LON, weight_kg=70,
            dob=date(1995, 1, 1), haemoglobin_level=14,
            availability_status="Active", screened_on=date.today(),
        ))
        self.db.flush()
        return uid

    def _invite(self):
        matched = process_matching_pipeline(
            self.db, LAT, LON, "A-", 5.0, exclude_user_ids=[self.patient])
        _, new = sync_match_records(self.db, self.req.request_id, matched)
        self.db.commit()
        return {m.donor_user_id: m.match_id for m in new}

    def _accept(self, group, match_id):
        return donor_accept_match(
            match_id, BackgroundTasks(), self.db, {"user_id": self.donors[group]})

    def test_every_group_is_alerted(self):
        self.assertEqual(set(self._invite()), set(self.donors.values()))

    def test_feeds_show_request_and_flag_compatibility(self):
        self._invite()
        for group, uid in self.donors.items():
            ok = group in ("A-", "O-")
            nearby = find_nearby_requests_for_donor(self.db, LAT, LON, uid)
            self.assertEqual([(r.blood_group_needed, r.can_donate) for r in nearby],
                             [("A-", ok)], group)
            feed = get_alert_feed("", self.db, {"user_id": uid})
            self.assertEqual([a.can_donate for a in feed.alerts], [ok], group)

    def test_other_group_can_offer_but_does_not_close_the_request(self):
        invites = self._invite()
        reply = self._accept("B+", invites[self.donors["B+"]])
        self.assertEqual(reply.status, "ACCEPTED")
        self.assertTrue(reply.recipient_contact["exchange"])
        self.assertEqual(self.req.status, "Pending")
        # A compatible donor can still accept, and that does close it.
        # (invitations stay open because the search has not ended)
        reply = self._accept("O-", invites[self.donors["O-"]])
        self.assertFalse(reply.recipient_contact["exchange"])
        self.assertEqual(self.req.status, "Fulfilled")

    def test_replacement_offers_are_limited_to_units_needed(self):
        invites = self._invite()
        self._accept("B+", invites[self.donors["B+"]])
        with self.assertRaises(HTTPException) as caught:
            self._accept("AB+", invites[self.donors["AB+"]])
        self.assertEqual(caught.exception.status_code, 409)

    def test_confirmed_replacement_donation_completes_the_request(self):
        invites = self._invite()
        match_id = invites[self.donors["B+"]]
        self._accept("B+", match_id)
        code = self.db.get(DonorMatchResponse, match_id).donation_code
        verify_donation(BackgroundTasks(), match_id, VerifyDonationSchema(code=code),
                        self.db, {"user_id": self.donors["B+"]})
        self.assertEqual(self.req.status, "Fulfilled")
        history = recipient_history(self.db, {"user_id": self.patient})
        self.assertEqual(history["total_received"], 0)  # not blood they were given
        self.assertTrue(history["received"][0]["exchange"])

    def test_waits_at_max_radius_for_a_replacement_donation(self):
        invites = self._invite()
        self._accept("B+", invites[self.donors["B+"]])
        self.req.current_radius_km = 50.0
        self.req.search_updated_at = datetime.utcnow() - timedelta(minutes=5)
        self.db.commit()
        with mock.patch.object(search_engine, "SessionLocal", self.sessions):
            search_engine._run_escalation_cycle()
            self.db.refresh(self.req)
            self.assertEqual(self.req.status, "Pending")
            self.req.search_updated_at = datetime.utcnow() - timedelta(hours=49)
            self.db.commit()
            search_engine._run_escalation_cycle()
        self.db.refresh(self.req)
        self.assertEqual(self.req.status, "Unfulfilled")

    def test_withdrawn_replacement_offer_does_not_reopen_a_closed_request(self):
        invites = self._invite()
        self._accept("B+", invites[self.donors["B+"]])
        self._accept("O-", invites[self.donors["O-"]])
        withdraw_donor_matches(self.db, self.donors["B+"], include_accepted=True)
        self.assertEqual(self.req.status, "Fulfilled")


if __name__ == "__main__":
    unittest.main()

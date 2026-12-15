"""Run from ibdms_backend:  python -m unittest tests.test_donor_alert_list -v"""
import unittest
from datetime import datetime, timedelta

from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker

from config.database import Base
from controllers.matching_service import find_nearby_requests_for_donor
from models import BloodRequest, DonorMatchResponse, RecipientProfile, User
from routes.blood_routes import cancel_blood_request

# The request, and a phone with no GPS fix reporting central Karachi (~20 km away).
HERE = (24.90, 67.19)
FAR = (24.8607, 67.0011)


class DonorAlertList(unittest.TestCase):
    def setUp(self):
        self.engine = create_engine("sqlite://")
        Base.metadata.create_all(self.engine)
        self.db = sessionmaker(bind=self.engine)()
        patient, self.donor = (
            User(full_name=n, email=f"{n}@example.com", phone_number="1", blood_group="A+")
            for n in ("patient", "donor"))
        self.db.add_all([patient, self.donor])
        self.db.flush()
        self.patient_id = patient.user_id
        profile = RecipientProfile(user_id=patient.user_id)
        self.db.add(profile)
        self.db.flush()
        self.req = BloodRequest(
            recipient_id=profile.recipient_id, blood_group_needed="A+", units_required=1,
            urgency_level="Critical", request_latitude=HERE[0], request_longitude=HERE[1],
            status="Pending", current_radius_km=5.0)
        self.db.add(self.req)
        self.db.flush()
        self.match = DonorMatchResponse(
            request_id=self.req.request_id, donor_user_id=self.donor.user_id, status="FOUND",
            distance_km=1.0, expires_at=datetime.utcnow() + timedelta(seconds=60),
            updated_at=datetime.utcnow())
        self.db.add(self.match)
        self.db.commit()

    def tearDown(self):
        self.db.close()
        self.engine.dispose()

    def listed(self):
        self.db.commit()
        return find_nearby_requests_for_donor(self.db, *FAR, self.donor.user_id)

    def test_invitation_is_listed_even_if_the_phone_seems_far_away(self):
        self.assertEqual([r.match_status for r in self.listed()], ["FOUND"])

    def test_accepted_request_stays_after_it_is_fulfilled(self):
        self.match.status, self.req.status = "ACCEPTED", "Fulfilled"
        self.assertEqual([r.match_status for r in self.listed()], ["ACCEPTED"])

    def test_closed_invitation_shows_as_expired_for_a_while(self):
        self.match.status, self.req.status = "EXPIRED", "Fulfilled"
        self.assertEqual([r.match_status for r in self.listed()], ["EXPIRED"])
        self.match.updated_at = datetime.utcnow() - timedelta(minutes=3)
        self.assertEqual(self.listed(), [])

    def test_closed_invitations_do_not_clutter_a_live_list(self):
        old = BloodRequest(
            recipient_id=self.req.recipient_id, blood_group_needed="A+", units_required=1,
            urgency_level="Critical", request_latitude=HERE[0], request_longitude=HERE[1],
            status="Unfulfilled", current_radius_km=5.0)
        self.db.add(old)
        self.db.flush()
        self.db.add(DonorMatchResponse(
            request_id=old.request_id, donor_user_id=self.donor.user_id, status="EXPIRED",
            distance_km=1.0, updated_at=datetime.utcnow()))
        self.assertEqual([r.match_status for r in self.listed()], ["FOUND"])

    def test_cancelling_removes_the_alert_even_after_acceptance(self):
        self.match.status, self.req.status = "ACCEPTED", "Fulfilled"
        self.db.commit()
        cancel_blood_request(self.req.request_id, self.db, {"user_id": self.patient_id})
        self.assertEqual(self.listed(), [])
        self.assertEqual(self.match.status, "EXPIRED")


if __name__ == "__main__":
    unittest.main()

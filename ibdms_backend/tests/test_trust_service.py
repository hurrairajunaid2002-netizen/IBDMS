"""Run from ibdms_backend:  python -m unittest tests.test_trust_service -v"""
import unittest
from datetime import date, timedelta

from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker

from config.database import Base
import models.user, models.donor, models.request, models.match, models.history  # noqa: F401,E401
from models.donor import DonorProfile
from models.history import DonorDonationHistory
from models.user import User
from controllers import trust_service as ts


class TrustFormula(unittest.TestCase):
    def test_score_is_20_percent_per_donation_capped_at_100(self):
        self.assertEqual([ts.trust_from_count(n)["score"] for n in range(0, 8)],
                         [0, 20, 40, 60, 80, 100, 100, 100])

    def test_four_donations_is_80_percent_established(self):
        t = ts.trust_from_count(4)
        self.assertEqual((t["score"], t["level"]), (80, "Established Donor"))
        self.assertEqual((t["next_level"], t["donations_to_next"]), ("Trusted Donor", 1))

    def test_level_boundaries(self):
        names = {n: ts.trust_from_count(n)["level"] for n in range(0, 7)}
        self.assertEqual(names, {0: "New Donor", 1: "Verified Donor", 2: "Verified Donor",
                                 3: "Established Donor", 4: "Established Donor",
                                 5: "Trusted Donor", 6: "Trusted Donor"})

    def test_top_level_has_no_next_and_new_donor_points_to_first(self):
        top = ts.trust_from_count(5)
        self.assertIsNone(top["next_level"]); self.assertIsNone(top["donations_to_next"])
        new = ts.trust_from_count(0)
        self.assertEqual((new["next_level"], new["donations_to_next"]), ("Verified Donor", 1))

    def test_bad_input_is_safe(self):
        self.assertEqual(ts.trust_from_count(-3)["score"], 0)
        self.assertEqual(ts.trust_from_count(None)["score"], 0)


class TrustFromHistory(unittest.TestCase):
    def setUp(self):
        self.engine = create_engine("sqlite://")
        Base.metadata.create_all(self.engine)
        self.db = sessionmaker(bind=self.engine)()
        u = User(full_name="Test Donor", email="d@example.com", phone_number="1", blood_group="O+")
        self.db.add(u); self.db.flush()
        self.donor = DonorProfile(user_id=u.user_id, gps_latitude=24.9, gps_longitude=67.0,
                                  weight_kg=70, dob=date(1995, 1, 1), haemoglobin_level=14)
        self.db.add(self.donor); self.db.flush()
        self.user = u

    def tearDown(self):
        self.db.close()
        self.engine.dispose()

    def add(self, days_ago, via="CODE"):
        row = DonorDonationHistory(donor_id=self.donor.donor_id,
                                   donated_on=date.today() - timedelta(days=days_ago),
                                   units=1, verified_via=via)
        self.db.add(row); self.db.flush()
        return row

    def test_only_code_verified_donations_count(self):
        self.add(400); self.add(300); self.add(200, via="RECIPIENT")
        self.assertEqual(ts.trust_for_donor(self.db, self.donor.donor_id)["verified_donations"], 2)
        self.assertEqual(ts.trust_for_donor(self.db, self.donor.donor_id)["score"], 40)

    def test_new_donor_with_no_history_is_zero(self):
        self.assertEqual(ts.trust_for_donor(self.db, self.donor.donor_id)["score"], 0)

    def test_by_user_id_and_non_donor_omitted(self):
        self.add(100)
        got = ts.trust_for_user_ids(self.db, [self.user.user_id, 999999])
        self.assertEqual(got[self.user.user_id]["score"], 20)
        self.assertNotIn(999999, got)

    def test_snapshot_records_score_after_each_donation(self):
        scores = []
        for days in (400, 300, 200):
            row = self.add(days)
            ts.snapshot_score(self.db, row)
            scores.append(row.trust_score_after)
        self.assertEqual(scores, [20, 40, 60])

    def test_recipient_confirmed_donation_does_not_raise_snapshot(self):
        self.add(300); 
        row = self.add(200, via="RECIPIENT"); ts.snapshot_score(self.db, row)
        self.assertEqual(row.trust_score_after, 20)

    def test_backfill_is_correct_and_idempotent(self):
        rows = [self.add(400), self.add(300, via="RECIPIENT"), self.add(200)]
        self.assertEqual(ts.backfill_snapshots(self.db), 3)
        self.assertEqual([r.trust_score_after for r in rows], [20, 20, 40])
        self.assertEqual(ts.backfill_snapshots(self.db), 0)


class TrustPush(TrustFromHistory):
    """The donor's app is pushed the new score the moment a donation is recorded."""

    def test_push_carries_the_fresh_score_to_the_donor(self):
        from types import SimpleNamespace
        from controllers.ws_hub import hub
        from routes.alerts_routes import _push_trust_updated

        for days in (400, 300, 200, 100):
            self.add(days)
        hub._queue.clear()
        trust = _push_trust_updated(self.db, SimpleNamespace(donor_user_id=self.user.user_id))

        self.assertEqual(trust["score"], 80)
        user_id, payload = hub._queue.pop()
        self.assertEqual(user_id, self.user.user_id)
        self.assertEqual(payload["type"], "trust_updated")
        self.assertEqual(payload["trust"], trust)
        self.assertEqual(payload["trust"]["level"], "Established Donor")


if __name__ == "__main__":
    unittest.main()

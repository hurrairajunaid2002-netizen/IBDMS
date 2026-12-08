"""
Fictional Pakistani demo data for testing and demonstrations.

    venv\\Scripts\\python scripts\\seed_demo_data.py            add (does nothing if present)
    venv\\Scripts\\python scripts\\seed_demo_data.py --remove   delete the demo data only

Every demo account has an email ending in ".demo@example.com".
Demo password: Demo@12345 (override with the DEMO_PASSWORD environment variable).

Demo accounts must never reach real users: donors are created Inactive with no
medical screening, so matching skips them, and no request is left Pending.
"""

import os
import random
import sys
from collections import defaultdict
from datetime import date, datetime, time, timedelta

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from passlib.context import CryptContext  # noqa: E402

from config.database import SessionLocal  # noqa: E402
from controllers.blood_compatibility import is_donor_compatible  # noqa: E402
from controllers.matching_engine import calculate_haversine_distance  # noqa: E402
from controllers.trust_service import VERIFIED_BY_CODE, VERIFIED_BY_RECIPIENT, trust_from_count  # noqa: E402
from models import (  # noqa: E402
    BloodRequest, DonorDonationHistory, DonorMatchResponse, DonorProfile,
    RecipientProfile, RecipientReceiptHistory, User,
)

MARKER = ".demo@example.com"
DONORS, RECIPIENTS = 105, 45
rng = random.Random(2026)

MALE = ("Ahmed Ali Bilal Danish Fahad Faisal Hamza Haris Hassan Imran Junaid Kamran Kashif Noman "
        "Owais Rizwan Saad Salman Shahzaib Talha Umar Usman Waleed Waqas Yasir Zain Zeeshan Adeel "
        "Arslan Asad Fawad Mudassir Nabeel Sohaib Taimoor").split()
FEMALE = ("Aiman Amna Areeba Ayesha Bushra Fatima Hafsa Hina Iqra Kinza Laiba Maham Mahnoor Maryam "
          "Mehwish Nida Noor Rabia Rimsha Sadia Sana Sidra Sundas Zainab Zara Anum Komal Saima").split()
SURNAMES = ("Khan Ahmed Malik Qureshi Siddiqui Butt Chaudhry Sheikh Raza Hussain Abbasi Baig Mirza "
            "Ansari Bhatti Rajput Awan Gillani Shah Memon Baloch Durrani Yousafzai Khattak Soomro "
            "Javed Iqbal Akhtar Nawaz Farooqi").split()

# city: (latitude, longitude, hospital, weight)
CITIES = {
    "Karachi": (24.8607, 67.0011, "Indus Hospital", 22),
    "Lahore": (31.5204, 74.3587, "Services Hospital", 20),
    "Islamabad": (33.6844, 73.0479, "PIMS Hospital", 12),
    "Rawalpindi": (33.5651, 73.0169, "Holy Family Hospital", 10),
    "Faisalabad": (31.4504, 73.1350, "Allied Hospital", 9),
    "Multan": (30.1575, 71.5249, "Nishtar Hospital", 8),
    "Peshawar": (34.0151, 71.5249, "Lady Reading Hospital", 8),
    "Quetta": (30.1798, 66.9750, "Civil Hospital Quetta", 4),
    "Hyderabad": (25.3960, 68.3578, "Liaquat University Hospital", 4),
    "Sialkot": (32.4945, 74.5229, "Allama Iqbal Memorial Hospital", 3),
}
# Approximate population spread, with the rare groups still present.
GROUPS = {"B+": 31, "O+": 30, "A+": 22, "AB+": 8, "O-": 3, "B-": 3, "A-": 2, "AB-": 1}


def pick_weighted(table):
    return rng.choices(list(table), weights=list(table.values()))[0]


def near(city):
    lat, lon = CITIES[city][:2]
    return round(lat + rng.uniform(-0.04, 0.04), 6), round(lon + rng.uniform(-0.04, 0.04), 6)


def at(day):
    return datetime.combine(day, time(rng.randint(4, 12), rng.randint(0, 59)))


def years_ago(years):
    return date.today() - timedelta(days=int(years * 365.25))


def make_people(db, password_hash):
    cities = {c: v[3] for c, v in CITIES.items()}
    names, people = set(), []
    for i in range(DONORS + RECIPIENTS):
        gender = "Female" if rng.random() < 0.38 else "Male"
        while True:
            first = rng.choice(FEMALE if gender == "Female" else MALE)
            last = rng.choice(SURNAMES)
            if (first, last) not in names:
                names.add((first, last))
                break
        is_donor = i < DONORS
        # The first ten of each kind cover every city once.
        position = i if is_donor else i - DONORS
        city = list(CITIES)[position] if position < len(CITIES) else pick_weighted(cities)
        group = list(GROUPS)[i % 8] if i < 16 else pick_weighted(GROUPS)
        if not is_donor and position < len(CITIES):
            group = "AB+"  # every city has a recipient who can take any donor
        user = User(
            full_name=f"{first} {last}",
            email=f"{first}.{last}".lower() + MARKER,
            password_hash=password_hash,
            role="Donor" if is_donor else "Recipient",
            phone_number=f"+92-300-00{i + 10000:05d}",  # 00-prefixed: not a dialable subscriber
            gender=gender,
            blood_group=group,
            created_at=at(date.today() - timedelta(days=rng.randint(1250, 1500))),
        )
        db.add(user)
        people.append({"user": user, "city": city, "donor": is_donor})
    db.flush()
    return people


def donation_dates(count):
    """Dates on a fortnightly grid, at least 70 days apart, the latest 70+ days ago."""
    step, dates = rng.randint(5, 14), []
    for _ in range(count):
        dates.append(date.today() - timedelta(days=14 * step))
        step += rng.randint(5, 9)
    return dates


def seed(db):
    if db.query(User).filter(User.email.like(f"%{MARKER}")).count():
        print("Demo data is already present; nothing added.")
        return

    password_hash = CryptContext(schemes=["bcrypt"], deprecated="auto").hash(
        os.getenv("DEMO_PASSWORD", "Demo@12345"))
    people = make_people(db, password_hash)

    # How many donations each donor has: new, 1-2, 3-4 and 5-7.
    counts = [0] * 12 + [1] * 22 + [2] * 20 + [3] * 17 + [4] * 14 + [5] * 9 + [6] * 7 + [7] * 4
    rng.shuffle(counts)

    slots = defaultdict(list)  # (city, date) -> donors who gave there that day
    for person, count in zip(people[:DONORS], counts):
        user = person["user"]
        lat, lon = near(person["city"])
        profile = DonorProfile(
            user_id=user.user_id, gps_latitude=lat, gps_longitude=lon,
            weight_kg=rng.randint(55, 92) if user.gender == "Male" else rng.randint(51, 75),
            dob=years_ago(rng.uniform(22, 47)),
            haemoglobin_level=round(rng.uniform(13.2, 16.5) if user.gender == "Male"
                                    else rng.uniform(12.5, 14.8), 1),
            availability_status="Inactive", is_locked=False, screened_on=None, dob_verified=False,
        )
        db.add(profile)
        person.update(profile=profile, lat=lat, lon=lon)
        for day in donation_dates(count):
            slots[(person["city"], day)].append(person)

    recipients = defaultdict(list)  # city -> recipients
    for person in people[DONORS:]:
        lat, lon = near(person["city"])
        profile = RecipientProfile(
            user_id=person["user"].user_id, hospital_name=CITIES[person["city"]][2],
            default_latitude=lat, default_longitude=lon, created_at=person["user"].created_at,
        )
        db.add(profile)
        person.update(profile=profile, lat=lat, lon=lon, requests=0)
        recipients[person["city"]].append(person)
    db.flush()

    def add_request(person, units, status, opened, closed):
        bank = CITIES[person["city"]][2]
        request = BloodRequest(
            recipient_id=person["profile"].recipient_id,
            blood_group_needed=person["user"].blood_group,
            units_required=units,
            urgency_level=rng.choices(["Low", "Medium", "Critical"], weights=[2, 5, 3])[0],
            request_latitude=person["lat"], request_longitude=person["lon"],
            status=status, current_radius_km=50.0 if status == "Unfulfilled" else 10.0,
            matched_count=units if status == "Fulfilled" else 0,
            meeting_bank_name=f"{bank} Blood Bank",
            meeting_bank_lat=CITIES[person["city"]][0], meeting_bank_lon=CITIES[person["city"]][1],
            created_at=opened, closed_at=closed,
        )
        db.add(request)
        db.flush()
        person["requests"] += 1
        return request

    # Fulfilled requests: each one is backed by the donations that filled it.
    verified = defaultdict(int)
    for (city, day), donors in sorted(slots.items(), key=lambda s: (s[0][1], s[0][0])):
        waiting = list(donors)
        while waiting:
            group, chosen, fits = [], None, recipients[city]
            for donor in list(waiting):
                able = [r for r in fits if is_donor_compatible(
                    donor["user"].blood_group, r["user"].blood_group)]
                if able and len(group) < 3:
                    group.append(donor)
                    waiting.remove(donor)
                    fits = able
            chosen = min(fits, key=lambda r: (r["requests"], rng.random()))
            closed = at(day)
            request = add_request(chosen, len(group), "Fulfilled",
                                  closed - timedelta(hours=rng.randint(2, 40)), closed)
            for donor in group:
                match = DonorMatchResponse(
                    request_id=request.request_id, donor_user_id=donor["user"].user_id,
                    status="COMPLETED",
                    distance_km=round(calculate_haversine_distance(
                        chosen["lat"], chosen["lon"], donor["lat"], donor["lon"]), 2),
                    created_at=request.created_at, updated_at=closed,
                )
                db.add(match)
                db.flush()
                method = VERIFIED_BY_RECIPIENT if rng.random() < 0.08 else VERIFIED_BY_CODE
                donor_id = donor["profile"].donor_id
                if method == VERIFIED_BY_CODE:
                    verified[donor_id] += 1
                db.add(DonorDonationHistory(
                    donor_id=donor_id, match_id=match.match_id, request_id=request.request_id,
                    donated_on=day, units=1, verified_via=method,
                    trust_score_after=trust_from_count(verified[donor_id])["score"],
                    created_at=closed,
                ))
                db.add(RecipientReceiptHistory(
                    recipient_id=request.recipient_id, match_id=match.match_id,
                    request_id=request.request_id, received_on=day, units=1, created_at=closed,
                ))

    # Requests that closed without a donation. Everyone has at least one request.
    statuses = ["Cancelled"] * 24 + ["Unfulfilled"] * 14 + ["Expired"] * 10
    rng.shuffle(statuses)
    everyone = sorted(people[DONORS:], key=lambda r: r["requests"])
    for i, status in enumerate(statuses):
        opened = at(date.today() - timedelta(days=rng.randint(3, 700)))
        add_request(everyone[i % len(everyone)], rng.randint(1, 3), status, opened,
                    opened + timedelta(hours=rng.randint(1, 48)))

    db.commit()
    print("Demo data added.")


def remove(db):
    users = db.query(User.user_id).filter(User.email.like(f"%{MARKER}"))
    ids = {u for (u,) in users}
    if not ids:
        print("No demo data to remove.")
        return
    donor_ids = {d for (d,) in db.query(DonorProfile.donor_id).filter(DonorProfile.user_id.in_(ids))}
    recipient_ids = {r for (r,) in db.query(RecipientProfile.recipient_id)
                     .filter(RecipientProfile.user_id.in_(ids))}
    request_ids = {q for (q,) in db.query(BloodRequest.request_id)
                   .filter(BloodRequest.recipient_id.in_(recipient_ids))}
    # A demo account used live could share records with a real one: stop, don't guess.
    shared = [m for m in db.query(DonorMatchResponse)
              if (m.donor_user_id in ids) != (m.request_id in request_ids)]
    if shared:
        sys.exit(f"Stopped: {len(shared)} match(es) link demo and real accounts "
                 f"(match ids {[m.match_id for m in shared]}). Nothing was removed.")

    def delete(model, column, values):
        db.query(model).filter(column.in_(values)).delete(synchronize_session=False)

    delete(DonorDonationHistory, DonorDonationHistory.donor_id, donor_ids)
    delete(RecipientReceiptHistory, RecipientReceiptHistory.recipient_id, recipient_ids)
    delete(DonorMatchResponse, DonorMatchResponse.request_id, request_ids)
    delete(BloodRequest, BloodRequest.request_id, request_ids)
    delete(DonorProfile, DonorProfile.donor_id, donor_ids)
    delete(RecipientProfile, RecipientProfile.recipient_id, recipient_ids)
    delete(User, User.user_id, ids)  # chat rows cascade
    db.commit()
    print(f"Removed {len(ids)} demo accounts and their records.")


if __name__ == "__main__":
    session = SessionLocal()
    try:
        (remove if "--remove" in sys.argv else seed)(session)
    finally:
        session.close()

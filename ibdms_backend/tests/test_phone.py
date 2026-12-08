"""Run from ibdms_backend:  python -m unittest tests.test_phone -v"""
import unittest

from pydantic import ValidationError

from schemas.auth_schema import CompleteProfileSchema
from schemas.phone import has_valid_mobile, require_mobile


class Phone(unittest.TestCase):
    def test_only_eleven_digits_starting_03_are_accepted(self):
        self.assertEqual(require_mobile("03001234567"), "03001234567")
        for bad in ("", "0300123456", "030012345678", "04001234567", "031573303/",
                    "0300-1234567", "+923001234567", "abcdefghijk"):
            with self.assertRaises(ValueError, msg=bad):
                require_mobile(bad)

    def test_profile_form_is_rejected_with_a_bad_number(self):
        with self.assertRaises(ValidationError):
            CompleteProfileSchema(phone_number="12345678", blood_group="A+", weight_kg=60)

    def test_saved_numbers_in_international_form_still_count(self):
        self.assertTrue(has_valid_mobile("+92-300-0010000"))
        self.assertFalse(has_valid_mobile("031573303/"))


if __name__ == "__main__":
    unittest.main()

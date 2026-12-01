"""Regression fixtures evaluated using Thermo Fisher's public v4 calculator."""

import unittest

from primer_tm import _run_checks, calculate_pair, fragment_profile


class PrimerTmTests(unittest.TestCase):
    def test_profiles_match_website_primer_and_pair_temperatures(self):
        cases = (
            ("ACGTTGCACTACGCATACGA", "GTCGATACCTGCATGAATCGGTAC", 0.5,
             {"phusion": (64.7, 67.6, 64.7), "superfi": (65.0, 65.9, 65.0), "taq": (57.7, 61.8, 57.7)}),
            ("GGCATGTGCATCGCTTATGCATTA", "GCCCTAACGGATGACTAGCATTGC", 0.25,
             {"phusion": (70.4, 69.4, 72.0), "superfi": (66.3, 67.5, 66.3), "taq": (61.3, 63.9, 61.3)}),
            ("GC" * 18, "CG" * 20, 1.0,
             {"phusion": (95.0, 95.0, 72.0), "superfi": (95.0, 95.0, 72.0), "taq": (85.3, 85.3, 72.0)}),
        )
        for forward, reverse, concentration, profiles in cases:
            for profile, expected in profiles.items():
                with self.subTest(profile=profile, length=len(forward), concentration=concentration):
                    result = calculate_pair(profile, forward, reverse, concentration)
                    observed = tuple(round(result[key], 1)
                                     for key in ("forwardTm", "reverseTm", "annealingTemperature"))
                    self.assertEqual(observed, expected)

    def test_inputs_are_validated_and_taq_uses_fixed_concentration(self):
        forward, reverse = "acgt cgat gcta", "catggga cctg"
        self.assertEqual(calculate_pair("taq", forward, reverse, 0.2),
                         calculate_pair("taq", forward, reverse, 0.5))
        for invalid in ("", "NaN", "inf", "-0.2"):
            with self.subTest(concentration=invalid), self.assertRaisesRegex(ValueError, "finite, positive"):
                calculate_pair("phusion", forward, reverse, invalid)
        with self.assertRaisesRegex(ValueError, "using only A, C, G, and T"):
            calculate_pair("phusion", forward + "N", reverse)
        self.assertEqual(fragment_profile("  Phusion  DNA polymerase "), "phusion")
        self.assertIsNone(fragment_profile("Phusion Plus"))

    def test_run_checks_respect_temperature_boundaries_and_rejection_priority(self):
        cases = (
            ((69.0, 74.0, 69.0), (5.0, "standard", 69.0)),
            ((69.1, 74.1, 69.1), (5.0, "twoStep", 72.0)),
            ((69.1, 74.2, 69.1), (5.1, "rejected", None)),
            ((69.01, 74.02, 69.01), (5.0, "standard", 69.0)),
        )
        for temps, expected in cases:
            with self.subTest(temperatures=temps):
                self.assertEqual(_run_checks(*temps), expected)

    def test_gc_content_uses_both_annealing_sequences_and_strict_threshold(self):
        moderate = "gCgCgC aatt"
        high = "gCgCgCc att"
        boundary = calculate_pair("superfi", moderate, moderate)
        self.assertEqual((boundary["forwardGcPercent"], boundary["reverseGcPercent"]), (60.0, 60.0))
        self.assertFalse(boundary["highGcBufferSuggested"])
        for forward, reverse, expected in ((high, moderate, (70.0, 60.0)), (moderate, high, (60.0, 70.0))):
            result = calculate_pair("superfi", forward, reverse)
            self.assertEqual((result["forwardGcPercent"], result["reverseGcPercent"]), expected)
            self.assertTrue(result["highGcBufferSuggested"])

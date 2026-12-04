"""Validation gate tests; no upstream process or benchmark timing required."""
import unittest
from stock_tiers import EXPECTED, validate


class ValidationTest(unittest.TestCase):
    def fixture(self, marker="ZDAS_TIER|true|true"):
        return marker + "\n" + "\n".join(
            f"ZDAS_BENCH|{kind}|{r}|{r + 1}|0x{expected:x}"
            for (kind, r), expected in EXPECTED.items()
        )

    def test_oracle_known_independent_reference(self):
        self.assertEqual(EXPECTED["scalar", 0], 0x299AF1A5)
        self.assertEqual(EXPECTED["branch", 0], 0xB19EDA7B)
        self.assertEqual(EXPECTED["scalar", 7], 0x0005F32C)
        self.assertEqual(EXPECTED["branch", 7], 0x08702D5A)

    def test_valid(self):
        data = validate(self.fixture(), "ZDAS_TIER|true|true")
        self.assertEqual(data["branch"]["first_ns"], 1)
        self.assertEqual(data["branch"]["warm_median_ns"], 5)

    def test_corrupt(self):
        with self.assertRaises(ValueError):
            validate(self.fixture().replace("0x299af1a5", "0x299af1a4"))

    def test_duplicate(self):
        with self.assertRaises(ValueError):
            validate(self.fixture() + "\nZDAS_BENCH|scalar|0|1|0x299af1a5")

    def test_missing(self):
        with self.assertRaises(ValueError):
            validate("\n".join(self.fixture().splitlines()[:-1]))

    def test_fallback(self):
        with self.assertRaises(ValueError):
            validate(self.fixture("ZDAS_TIER|true|false"), "ZDAS_TIER|true|true")

    def test_malformed(self):
        with self.assertRaises(ValueError):
            validate(self.fixture().replace("|0|1|", "|0|NaN|", 1))


if __name__ == "__main__":
    unittest.main()

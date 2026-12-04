"""Strict own-provider marker, checksum and phase gate tests (no benchmark)."""
import unittest
from own_vs_stock import COMMON, LLVM, own_output
from stock_tiers import EXPECTED


class OwnOutputTest(unittest.TestCase):
    def fixture(self, tier):
        phases = COMMON | (LLVM if tier == "llvm" else set())
        lines = [f"ZDAS_OWN_PHASE|{name}|123" for name in sorted(phases)]
        lines.append(f"ZDAS_OWN_TIER|{tier}|2")
        if tier == "zjit":
            lines.append("ZDAS_OWN_CODE|84|144")
        lines.extend(f"ZDAS_BENCH|{kind}|{r}|{r + 1}|{expected}"
                     for (kind, r), expected in EXPECTED.items())
        return "\n".join(lines)

    def test_llvm(self):
        result = own_output(self.fixture("llvm"), "llvm")
        self.assertEqual(set(result["phases_ns"]), COMMON | LLVM)
        self.assertIsNone(result["native_code_bytes"])

    def test_native_zjit(self):
        result = own_output(self.fixture("zjit"), "zjit")
        self.assertEqual(result["native_code_bytes"], [84, 144])

    def test_bad_dispatch_not_native(self):
        with self.assertRaises(ValueError):
            own_output(self.fixture("llvm").replace("|llvm|2", "|llvm|1"), "llvm")

    def test_missing_duplicate_phase(self):
        for text in (self.fixture("llvm").replace("ZDAS_OWN_PHASE|lower_ns|123\n", ""),
                     self.fixture("zjit") + "\nZDAS_OWN_PHASE|provider_ready_ns|42"):
            with self.assertRaises(ValueError):
                own_output(text, "llvm" if "|llvm|2" in text else "zjit")

    def test_missing_code_size(self):
        with self.assertRaises(ValueError):
            own_output(self.fixture("zjit").replace("ZDAS_OWN_CODE|84|144\n", ""), "zjit")

    def test_wrong_checksum(self):
        with self.assertRaises(ValueError):
            own_output(self.fixture("llvm").replace(str(EXPECTED["scalar", 0]), "42", 1), "llvm")


if __name__ == "__main__":
    unittest.main()

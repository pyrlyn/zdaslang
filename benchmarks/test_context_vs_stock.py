import unittest
from context_vs_stock import checks, own, PHASES
from stock_tiers import EXPECTED


def sample():
    rows = ["ZDAS_TIER|true|true", "ZDAS_CALLER_TIER|false|false"]
    rows.extend(f"ZDAS_BENCH|{kind}|{r}|100|{value}" for (kind, r), value in EXPECTED.items())
    return "\n".join(rows)


class ContextValidator(unittest.TestCase):
    def test_exact_runtime_and_caller_markers(self):
        self.assertEqual(set(checks(sample())), {"scalar", "branch"})
        with self.assertRaises(RuntimeError):
            checks(sample().replace("ZDAS_CALLER_TIER|false|false", "ZDAS_CALLER_TIER|true|false"))
        with self.assertRaises(ValueError):
            checks(sample().replace("ZDAS_TIER|true|true", "ZDAS_TIER|false|true"))

    def test_context_install_restore_and_call_count(self):
        text = "\n".join(["ZDAS_CONTEXT_TIER|zjit|2|2|16"] +
                         [f"ZDAS_CONTEXT_PHASE|{name}|1" for name in PHASES])
        self.assertEqual(set(own(text, "zjit")), PHASES)
        with self.assertRaises(RuntimeError):
            own(text.replace("|2|2|16", "|2|1|16"), "zjit")
        with self.assertRaises(RuntimeError):
            own(text + "\nZDAS_CONTEXT_PHASE|provider_ns|2", "zjit")
        with self.assertRaises(RuntimeError):
            own(text.replace("ZDAS_CONTEXT_PHASE|frontend_ns|1", ""), "zjit")


if __name__ == "__main__":
    unittest.main()

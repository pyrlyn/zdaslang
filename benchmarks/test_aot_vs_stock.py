import unittest
from aot_vs_stock import AOT_PHASES, phases, verify_boundary, runtime_times


class AotValidator(unittest.TestCase):
    def test_phase_and_object_marker(self):
        text = "\n".join(["ZDAS_AOT_OBJECT|2"] + [f"ZDAS_OWN_PHASE|{name}|1" for name in AOT_PHASES])
        self.assertEqual(set(phases(text)), AOT_PHASES)
        with self.assertRaises(RuntimeError):
            phases(text.replace("ZDAS_AOT_OBJECT|2", "ZDAS_AOT_OBJECT|1"))
        with self.assertRaises(RuntimeError):
            phases(text + "\nZDAS_OWN_PHASE|aot_emit_ns|1")

    def test_boundary_coverage_and_mismatch(self):
        with self.assertRaises(RuntimeError):
            verify_boundary("ZDAS_AOT_VERIFY|0|0|1|0")
        with self.assertRaises(RuntimeError):
            verify_boundary("ZDAS_AOT_VERIFY|0|0|0|0")  # incomplete
        with self.assertRaises(RuntimeError):
            verify_boundary("ZDAS_AOT_VERIFY|0|0|0|0\nZDAS_AOT_VERIFY|0|0|0|0")

    def test_runtime_phases(self):
        text = "ZDAS_AOT_SETUP_NS|10\nZDAS_AOT_TEARDOWN_NS|20"
        self.assertEqual(runtime_times(text), {"setup_ns": 10, "teardown_ns": 20})
        with self.assertRaises(RuntimeError):
            runtime_times(text + "\nZDAS_AOT_SETUP_NS|10")


if __name__ == "__main__":
    unittest.main()

import ast
import sys
import types
import unittest
from pathlib import Path
from types import SimpleNamespace

from dcxlab.ai import anomaly
from dcxlab.ai.kb import KnowledgeBase, tokenize
from dcxlab.ai.mechanic import CLAUDE_MODEL, Fault, Mechanic, Reading, Snapshot, is_generic, policy_scan

AI_DIR = Path(__file__).resolve().parents[1] / "dcxlab" / "ai"
FORBIDDEN_IMPORTS = {"link", "gateway_emu", "diag_client", "isotp", "vbus", "ecu_sim", "socket", "serial"}


class IsolationTests(unittest.TestCase):
    def test_ai_package_has_no_path_to_the_vehicle(self):
        for path in AI_DIR.glob("*.py"):
            tree = ast.parse(path.read_text(encoding="utf-8"))
            for node in ast.walk(tree):
                names = []
                if isinstance(node, ast.Import):
                    names = [a.name for a in node.names]
                elif isinstance(node, ast.ImportFrom):
                    names = [node.module or ""] + [a.name for a in node.names]
                for name in names:
                    self.assertNotIn(name.split(".")[-1], FORBIDDEN_IMPORTS, f"{path.name} imports {name}")


class KnowledgeBaseTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.kb = KnowledgeBase.build()

    def test_builds_from_project_files(self):
        self.assertGreater(len(self.kb), 100)
        self.assertIsNotNone(self.kb.get("rule:dpf"))
        self.assertIsNotNone(self.kb.get("dtc:P0087"))

    def test_search_ranks_fault_code(self):
        ids = [h.document.id for h in self.kb.search("P0087 drivstofftrykk", k=3)]
        self.assertIn("dtc:P0087", ids)
        self.assertIn("rule:fuel-pressure", ids)

    def test_tokenize_splits_fault_code(self):
        self.assertEqual(tokenize("P2002-00 og DPF"), ["p2002", "00", "dpf"])

    def test_no_hits_for_nonsense(self):
        self.assertEqual(self.kb.search("zzqxv"), [])


class PolicyScanTests(unittest.TestCase):
    def test_flags_writes_and_security(self):
        levels = {f.text: f.level for f in policy_scan("Prøv 27 01, så 2E F1 90 og 0x3101FF00.")}
        self.assertEqual(levels["27 01"], "BLOCKED")
        self.assertEqual(levels["2E F1 90"], "BLOCKED")
        self.assertEqual(levels["0x3101FF00"], "L3")

    def test_reads_are_not_flagged(self):
        self.assertEqual(policy_scan("Les VIN med 09 02 eller 22 F1 90. P2002 i 2016-modellen."), [])


class MechanicTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.m = Mechanic.default()

    def test_findings_cite_rules_and_say_unknown(self):
        snap = Snapshot("SALTEST", [Fault("P2002-00"), Fault("P0087-16"), Fault("C1A20-64", "ABS")],
                        {"rpm": Reading(740), "battery_v": Reading(12.9, "V")})
        by_id = {f.id: f for f in self.m.analyze(snap)}
        self.assertIn("pattern:dpf", by_id)
        self.assertIn("pattern:fuel", by_id)
        self.assertIn("reading:charge-low", by_id)
        unknown = by_id["dtc:ABS:C1A20-64"]
        self.assertEqual(unknown.verification, "unknown")
        self.assertIn("Produsentspesifikk", unknown.explanation)
        self.assertIn("Feiltype", by_id["dtc:ECM:P0087-16"].explanation)

    def test_critical_coolant_sorts_first(self):
        findings = self.m.analyze(Snapshot(readings={"coolant_c": Reading(118, "°C")}))
        self.assertEqual(findings[0].severity_label, "Kritisk")

    def test_empty_snapshot(self):
        self.assertEqual(self.m.analyze(Snapshot())[0].id, "none")

    def test_generic_code_ranges(self):
        self.assertTrue(is_generic("P0087"))
        self.assertTrue(is_generic("P2002"))
        self.assertTrue(is_generic("U0100"))
        self.assertFalse(is_generic("P1234"))
        self.assertFalse(is_generic("C1A20"))

    def test_local_answer_requires_sources(self):
        ans = self.m.answer("zzqxv")
        self.assertEqual(ans.sources, [])
        self.assertIn("svarer ikke uten kilde", ans.summary)

    def test_prompt_hides_vin_by_default(self):
        snap = Snapshot("SALLAAAA1GA000000", [Fault("P0087")])
        hits = self.m.kb.search("P0087")
        self.assertNotIn("SALLAAAA1GA000000", Mechanic.build_prompt("q", hits, snap, share_vin=False))
        self.assertIn("SALLAAAA1GA000000", Mechanic.build_prompt("q", hits, snap, share_vin=True))


class FakeAnthropic(types.ModuleType):
    """Stands in for the anthropic SDK so the Claude path is tested without network or credentials."""

    class APIError(Exception):
        pass

    class AuthenticationError(APIError):
        pass

    class APIConnectionError(APIError):
        pass

    class APIStatusError(APIError):
        status_code = 500

    def __init__(self, reply: str, stop_reason: str = "end_turn"):
        super().__init__("anthropic")
        self.calls = []
        fake = self

        class _Stream:
            def __init__(self, kwargs):
                fake.calls.append(kwargs)

            def __enter__(self):
                return self

            def __exit__(self, *exc):
                return False

            def get_final_message(self):
                return SimpleNamespace(stop_reason=stop_reason, content=[SimpleNamespace(type="text", text=reply)])

        class _Client:
            messages = SimpleNamespace(stream=lambda **kw: _Stream(kw))

        self.Anthropic = lambda: _Client()


class ClaudePathTests(unittest.TestCase):
    def setUp(self):
        self.m = Mechanic.default()
        self.saved = sys.modules.get("anthropic")

    def tearDown(self):
        if self.saved is None:
            sys.modules.pop("anthropic", None)
        else:
            sys.modules["anthropic"] = self.saved

    def test_claude_answer_is_flagged_and_cited(self):
        fake = FakeAnthropic("Lavt trykk [1]. Verkstedet kan kjøre 31 01 FF 00.")
        sys.modules["anthropic"] = fake
        ans = self.m.answer("Hva betyr P0087?", Snapshot("SALSECRET", [Fault("P0087")]), use_llm=True)
        self.assertEqual(ans.mode, "claude")
        self.assertEqual(fake.calls[0]["model"], CLAUDE_MODEL)
        self.assertNotIn("SALSECRET", fake.calls[0]["messages"][0]["content"])
        self.assertTrue(any(f.level == "L3" for f in ans.flags))
        self.assertIn("sender aldri", ans.render())

    def test_refusal_falls_back_to_local(self):
        sys.modules["anthropic"] = FakeAnthropic("", stop_reason="refusal")
        ans = self.m.answer("Hva betyr P0087?", use_llm=True)
        self.assertEqual(ans.mode, "local (Claude utilgjengelig)")
        self.assertTrue(ans.sources)

    def test_no_sources_never_calls_model(self):
        fake = FakeAnthropic("x")
        sys.modules["anthropic"] = fake
        self.m.answer("zzqxv", use_llm=True)
        self.assertEqual(fake.calls, [])


class AnomalyTests(unittest.TestCase):
    def test_range_spike_flatline(self):
        rpm = [(t * 0.1, 800.0 + (t % 7)) for t in range(100)]
        rpm[70] = (7.0, 4800.0)
        found = anomaly.analyze({
            "pid:0C": rpm,
            "pid:05": [(0.0, 90.0), (1.0, 300.0)],
            "pid:0D": [(t * 0.1, 42.0) for t in range(80)],
        })
        kinds = {(a.signal, a.kind) for a in found}
        self.assertIn(("pid:0C", "spike"), kinds)
        self.assertIn(("pid:05", "range"), kinds)
        self.assertIn(("pid:0D", "flatline"), kinds)
        self.assertTrue(all(a.verification == "hypothesis" for a in found))

    def test_coolant_may_sit_still(self):
        self.assertEqual(anomaly.analyze({"pid:05": [(t, 88.0) for t in range(200)]}), [])


if __name__ == "__main__":
    unittest.main()

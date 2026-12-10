"""Evidence-bound AI mechanic for the lab (Python twin of DCXCore/AI/MechanicEngine.swift).

* analyze(): rule-based findings from fault codes and readings, each with evidence, sources and uncertainty.
* answer(): free-text questions answered from the local knowledge base; optionally explained by Claude.

Safety: this module has no path to a vehicle. It imports no transport or diagnostic client code. Any byte
sequence in an answer that the vehicle policy would block is flagged, so a reader never mistakes model
output for an approved command. Nothing here is ever sent anywhere except the optional Claude API call.
"""
from __future__ import annotations

import json
import re
from dataclasses import dataclass, field
from functools import lru_cache

from ..policy import Level, classify
from .kb import DATA_DIR, Document, Hit, KnowledgeBase

CLAUDE_MODEL = "claude-opus-5-5"

SYSTEM_PROMPT = """You are the explanation layer of Discovery Control X, a read-only diagnostic and research
tool for one 2016 Land Rover Discovery 4 (L319, 3.0 TDV6, EU). The owner reads your answer in an app.

Rules:
- Answer in Norwegian bokmål, short and concrete.
- Use only the numbered sources and the vehicle snapshot in the user message. Cite sources as [n].
  If they do not answer the question, say so plainly instead of filling the gap.
- Say how certain each statement is (standard, documented, probable, hypothesis, unknown). Never present
  an undocumented signal, code meaning or value as certain.
- Never write diagnostic request bytes, CAN frames, routine or SecurityAccess procedures, coding, CCF changes,
  flashing steps or anything else that writes to a control unit. For such work, refer to a workshop with
  JLR SDD/Pathfinder or a dedicated tool.
- For brakes, steering, airbags, immobiliser or anything safety-critical, recommend a qualified workshop.
- Prefer cheap, non-invasive checks (inspection, measurement, reading data) before replacing parts."""


# ---------------------------------------------------------------------------- data model

@dataclass(frozen=True)
class Fault:
    code: str  # "P2002-00" or "P2002"
    module: str = "ECM"
    status: int | None = None
    source: str = "UDS 19 02"


@dataclass(frozen=True)
class Reading:
    value: float
    unit: str = ""
    verification: str = "standard"


@dataclass
class Snapshot:
    vin: str | None = None
    faults: list[Fault] = field(default_factory=list)
    readings: dict[str, Reading] = field(default_factory=dict)

    def describe(self, include_vin: bool = False) -> str:
        lines = [f"VIN: {self.vin if include_vin and self.vin else '(skjult)'}"]
        for f in self.faults:
            status = f" status 0x{f.status:02X}" if f.status is not None else ""
            lines.append(f"Feilkode {f.code} fra {f.module} via {f.source}{status}")
        for key, r in self.readings.items():
            lines.append(f"Måling {key} = {r.value:g} {r.unit} ({r.verification})")
        return "\n".join(lines)


@dataclass(frozen=True)
class Finding:
    id: str
    title: str
    explanation: str
    severity: int  # 0 info, 1 advice, 2 warning, 3 critical
    evidence: tuple[str, ...]
    next_steps: tuple[str, ...]
    sources: tuple[str, ...]
    verification: str
    uncertainty: str

    SEVERITY_LABELS = ("Info", "Råd", "Advarsel", "Kritisk")

    @property
    def severity_label(self) -> str:
        return self.SEVERITY_LABELS[self.severity]


@dataclass(frozen=True)
class PolicyFlag:
    text: str
    level: str
    reason: str


@dataclass
class Answer:
    summary: str
    sources: list[Document]
    mode: str  # "local" | "claude" | "local (Claude utilgjengelig)"
    flags: list[PolicyFlag] = field(default_factory=list)
    note: str = ""

    def render(self) -> str:
        out = [f"[{self.mode}]", self.summary.strip()]
        if self.flags:
            out.append("\nMerk: svaret inneholder byte-sekvenser som bilpolicyen blokkerer. "
                       "DCX sender aldri tekst fra AI-mekanikeren til bilen:")
            out += [f"  - {f.text}: {f.level} ({f.reason})" for f in self.flags]
        if self.sources:
            out.append("\nKilder:")
            out += [f"  [{i}] {d.title} – {d.source} [{d.verification_label}]" for i, d in enumerate(self.sources, 1)]
        if self.note:
            out.append(f"\n{self.note}")
        return "\n".join(out)


# ---------------------------------------------------------------------------- policy scan of free text

_DANGEROUS_SIDS = {0x04, 0x08, 0x10, 0x11, 0x14, 0x23, 0x27, 0x28, 0x2C, 0x2E, 0x2F, 0x31,
                   0x34, 0x35, 0x36, 0x37, 0x3D, 0x85, 0x87}
_SPACED = re.compile(r"(?<![0-9A-Za-z])(?:0x)?[0-9A-Fa-f]{2}(?:[ :](?:0x)?[0-9A-Fa-f]{2})+(?![0-9A-Za-z])")
_PACKED = re.compile(r"(?<![0-9A-Za-z])(?:0x[0-9A-Fa-f]{4,}|[0-9]{0,2}[A-Fa-f][0-9A-Fa-f]{3,})(?![0-9A-Za-z])")


def policy_scan(text: str) -> list[PolicyFlag]:
    """Flags byte sequences in free text that the vehicle policy classifies as service level or blocked."""
    flags: list[PolicyFlag] = []
    seen: set[bytes] = set()
    for match in list(_SPACED.finditer(text)) + list(_PACKED.finditer(text)):
        raw = re.sub(r"0x|[ :]", "", match.group(0))
        if len(raw) % 2:
            continue
        try:
            req = bytes.fromhex(raw)
        except ValueError:
            continue
        if not req or req[0] not in _DANGEROUS_SIDS or req in seen:
            continue
        seen.add(req)
        level, reason = classify(req)
        if level in (Level.L3_SERVICE, Level.BLOCKED):
            flags.append(PolicyFlag(match.group(0), level.value, reason))
    return flags


# ---------------------------------------------------------------------------- knowledge helpers

@lru_cache(maxsize=1)
def _dtc_table() -> tuple[dict[str, dict], dict[str, str]]:
    doc = json.loads((DATA_DIR / "dtc_generic.json").read_text(encoding="utf-8"))
    codes = {c["code"].upper(): c for c in doc.get("codes", [])}
    ftb = {f["ftb"].upper(): f["description_no"] for f in doc.get("failure_types", [])}
    return codes, ftb


def is_generic(code: str) -> bool:
    """SAE J2012 generic code ranges, same rule as DTCCatalog.isGeneric in Swift."""
    c = code.upper()
    if len(c) < 2:
        return False
    if c[1] == "0":
        return True
    if c[1] == "2":
        return c[0] == "P"
    if c[1] == "3":
        return c[0] == "P" and len(c) > 2 and c[2] in "4567"
    return False


GENERIC_NOTE = "Basert på generisk OBD-betydning og vanlige dieselmønstre, ikke verifisert for din bil."

_PATTERNS = (
    ("pattern:dpf", "Mulig problem med partikkelfilter", 2, ("P2002", "P2463", "P242F", "P2458", "P2459", "P2453"),
     ("Unngå mange korte turer; en lengre tur i jevn fart kan gi passiv regenerering.",
      "Kontroller slanger og differansetrykksensor før filteret byttes.",
      "Tvungen regenerering bare med verksted- eller forhandlerverktøy."), ("rule:dpf",)),
    ("pattern:fuel", "Lavt drivstofftrykk", 2, ("P0087", "P0093"),
     ("Kontroller drivstoffilter og om det er luft i systemet.",
      "Se etter lekkasjer på lavtrykks- og returledninger.",
      "Logg skinnetrykk ved tomgang og under last."), ("rule:fuel-pressure",)),
    ("pattern:air", "Ladetrykk eller EGR", 1, ("P0299", "P0234", "P0401", "P0402", "P0403", "P2563"),
     ("Kontroller slanger og intercooler for lekkasjer.", "Sjekk aktuator og sensorledninger."), ("rule:egr-boost",)),
)


# ---------------------------------------------------------------------------- mechanic

class Mechanic:
    def __init__(self, kb: KnowledgeBase) -> None:
        self.kb = kb

    @classmethod
    def default(cls) -> "Mechanic":
        return cls(KnowledgeBase.build())

    def analyze(self, snapshot: Snapshot) -> list[Finding]:
        codes_table, ftb_table = _dtc_table()
        findings: list[Finding] = []
        bases = [f.code[:5].upper() for f in snapshot.faults]

        for fault in snapshot.faults:
            base = fault.code[:5].upper()
            evidence = (f"{fault.module} rapporterte {fault.code} via {fault.source}"
                        + (f" (status 0x{fault.status:02X})" if fault.status is not None else ""),)
            entry = codes_table.get(base)
            if entry:
                ftb = ftb_table.get(fault.code[6:8].upper()) if len(fault.code) >= 8 else None
                findings.append(Finding(
                    f"dtc:{fault.module}:{fault.code}", f"{fault.code}: {entry.get('description_no', '')}",
                    entry["description"] + "." + (f" Feiltype: {ftb}." if ftb else ""),
                    1 if base.startswith("U") else 2, evidence,
                    ("Lagre feilkodene i en rapport før noe annet gjøres.",), (f"dtc:{base}",), "standard",
                    "Kodebeskrivelsen er standard. Årsaken på din bil er ikke fastslått."))
            else:
                findings.append(Finding(
                    f"dtc:{fault.module}:{fault.code}", f"{fault.code}: ukjent betydning",
                    "Generisk kode som ikke finnes i den lokale katalogen ennå." if is_generic(base)
                    else "Produsentspesifikk kode. Betydningen er ikke dokumentert i DCX.",
                    1, evidence, ("Slå opp koden i Land Rover-dokumentasjon (SDD/TOPIx) eller med IIDTool.",),
                    ("rule:manufacturer-dtc",), "unknown", "DCX gjetter ikke på betydningen av udokumenterte koder."))

        for pid, title, severity, trigger, steps, rules in _PATTERNS:
            hit = [c for c in bases if c in trigger]
            if hit:
                evidence = tuple(f"Feilkode {c}" for c in hit)
                soot = snapshot.readings.get("dpf_soot_g")
                if pid == "pattern:dpf" and soot:
                    evidence += (f"Sotmengde {soot.value:g} g ({soot.verification})",)
                findings.append(Finding(pid, title, "", severity, evidence, steps, rules, "probable", GENERIC_NOTE))

        u_codes = [c for c in bases if c.startswith("U")]
        if len(u_codes) >= 2:
            findings.append(Finding("pattern:network", "Flere kommunikasjonsfeil samtidig", "", 2,
                                    tuple(f"Feilkode {c}" for c in u_codes),
                                    ("Mål batterispenning i hvile og med motor i gang.",
                                     "Kontroller jordpunkter og kontakter før moduler mistenkes."),
                                    ("rule:u-codes", "rule:voltage"), "probable", GENERIC_NOTE))

        rpm = snapshot.readings.get("rpm")
        running = bool(rpm and rpm.value > 400)
        volt = snapshot.readings.get("battery_v")
        if volt and volt.verification in ("standard", "documented", "verified", "probable"):
            if running and volt.value < 13.2:
                findings.append(Finding("reading:charge-low", "Lav ladespenning", "", 2,
                                        (f"Spenning {volt.value:.1f} V med motor i gang",),
                                        ("Kontroller dynamo, reim og batteripoler.",), ("rule:voltage",),
                                        "probable", GENERIC_NOTE))
            elif not running and volt.value < 12.2:
                findings.append(Finding("reading:battery-low", "Lav batterispenning", "", 1,
                                        (f"Hvilespenning {volt.value:.1f} V",),
                                        ("Lad batteriet og test det med batteritester.",), ("rule:voltage",),
                                        "probable", GENERIC_NOTE))
            elif volt.value > 15.2:
                findings.append(Finding("reading:charge-high", "Høy systemspenning", "", 2,
                                        (f"Spenning {volt.value:.1f} V",), ("Kontroller ladesystemet.",),
                                        ("rule:voltage",), "probable", GENERIC_NOTE))
        coolant = snapshot.readings.get("coolant_c")
        if coolant and coolant.value > 110:
            findings.append(Finding("reading:coolant-high", "Høy kjølevæsketemperatur", "", 3,
                                    (f"Kjølevæske {coolant.value:.0f} °C",),
                                    ("Stopp på trygt sted og la motoren kjøle seg ned.",
                                     "Kontroller kjølevæskenivå bare når motoren er kald."),
                                    ("rule:coolant",), "probable", GENERIC_NOTE))

        if not findings:
            findings.append(Finding("none", "Ingen funn i dataene",
                                    "Snapshotet inneholder ingen feilkoder eller avvik DCX kjenner til.", 0,
                                    (f"{len(snapshot.faults)} feilkoder, {len(snapshot.readings)} målinger",),
                                    ("Les feilkoder fra alle moduler som er verifisert på bilen.",), (),
                                    "standard", "Fravær av feilkoder betyr ikke at alt er i orden."))
        return sorted(findings, key=lambda f: -f.severity)

    def answer(self, question: str, snapshot: Snapshot | None = None, use_llm: bool = False,
               share_vin: bool = False, k: int = 5) -> Answer:
        query = question + (" " + " ".join(f.code[:5] for f in snapshot.faults) if snapshot else "")
        hits = self.kb.search(query, k=k)
        hits = [h for h in hits if h.score >= 0.3 * hits[0].score]  # drop weak tail matches
        local = self._local_answer(hits)
        if not use_llm:
            return local
        if not hits:
            return local  # never ask the model without sources
        return self._claude_answer(question, hits, snapshot, share_vin, fallback=local)

    @staticmethod
    def _local_answer(hits: list[Hit]) -> Answer:
        if not hits:
            return Answer("Fant ingen relevante kilder i den lokale kunnskapsbasen. DCX svarer ikke uten kilde.",
                          [], "local")
        lines = [f"- [{i}] {h.title} [{h.document.verification_label}]: {h.text[:400]}"
                 for i, h in enumerate(hits, 1)]
        summary = "Fra lokal kunnskapsbase (ikke verifisert på din bil):\n" + "\n".join(lines)
        return Answer(summary, [h.document for h in hits], "local", policy_scan(summary))

    @staticmethod
    def build_prompt(question: str, hits: list[Hit], snapshot: Snapshot | None, share_vin: bool) -> str:
        sources = "\n\n".join(f"[{i}] {h.title} ({h.source}; {h.document.verification_label})\n{h.text}"
                              for i, h in enumerate(hits, 1))
        parts = [f"<sources>\n{sources}\n</sources>"]
        if snapshot:
            parts.append(f"<snapshot>\n{snapshot.describe(include_vin=share_vin)}\n</snapshot>")
        parts.append(f"<question>\n{question}\n</question>")
        return "\n\n".join(parts)

    def _claude_answer(self, question: str, hits: list[Hit], snapshot: Snapshot | None, share_vin: bool,
                       fallback: Answer) -> Answer:
        def unavailable(reason: str) -> Answer:
            fallback.mode = "local (Claude utilgjengelig)"
            fallback.note = reason
            return fallback

        try:
            import anthropic
        except ImportError:
            return unavailable("Claude-svar krever pakken anthropic: pip install anthropic")
        try:
            client = anthropic.Anthropic()
        except Exception as exc:  # credentials could not be resolved
            return unavailable(f"Fant ingen Claude-legitimasjon ({type(exc).__name__}). "
                               "Kjør `ant auth login` eller sett ANTHROPIC_API_KEY.")
        try:
            with client.messages.stream(
                model=CLAUDE_MODEL,
                max_tokens=8000,
                system=SYSTEM_PROMPT,
                output_config={"effort": "medium"},
                messages=[{"role": "user", "content": self.build_prompt(question, hits, snapshot, share_vin)}],
            ) as stream:
                message = stream.get_final_message()
        except anthropic.AuthenticationError:
            return unavailable("Ugyldig Claude-legitimasjon. Kjør `ant auth login` eller sett ANTHROPIC_API_KEY.")
        except anthropic.APIConnectionError:
            return unavailable("Ingen nettverksforbindelse til Claude API.")
        except anthropic.APIStatusError as exc:
            return unavailable(f"Claude API svarte med feil {exc.status_code}.")

        if message.stop_reason == "refusal":
            return unavailable("Claude avslo å svare på dette spørsmålet.")
        text = "".join(block.text for block in message.content if block.type == "text").strip()
        if not text:
            return unavailable("Claude returnerte ikke noe tekstsvar.")
        note = "Svaret ble kuttet (max_tokens)." if message.stop_reason == "max_tokens" else ""
        return Answer(text, [h.document for h in hits], "claude", policy_scan(text), note)

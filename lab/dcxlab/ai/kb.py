"""Local knowledge base: BM25 search over the project's own data files and research documents.

Every document carries its source and verification level, so answers can cite where a statement
comes from and how certain it is. Nothing is fetched from the network.
"""
from __future__ import annotations

import json
import math
import re
from collections import Counter
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
DATA_DIR = ROOT / "data"

# Same verification vocabulary as the Swift app and the data files.
VERIFICATION_LABELS = {
    "standard": "Standard",
    "documented": "Dokumentert",
    "verified": "Verifisert",
    "probable": "Sannsynlig",
    "hypothesis": "Hypotese",
    "unknown": "Ukjent",
}

# Generic engineering rules shared with ios/Packages/DCXKit/Sources/DCXCore/AI/MechanicEngine.swift.
RULE_ARTICLES: dict[str, tuple[str, str, str]] = {
    "rule:dpf": (
        "Partikkelfilter (DPF) – sot og regenerering",
        "P2002, P2463, P242F, P2458 og P2459 peker mot partikkelfilteret: sotmengde, aske, effektivitet eller "
        "regenereringssyklus. Korte turer hindrer passiv regenerering. Sjekk differansetrykksensor (P2453) og "
        "slanger før filteret byttes. Tvungen regenerering gjøres med verksted-/forhandlerverktøy.",
        "SAE J2012 + docs/research/01-kjoretoy-diagnostikk.md §4.3",
    ),
    "rule:fuel-pressure": (
        "Drivstofftrykk (common rail)",
        "P0087 betyr for lavt trykk i skinne eller system. Vanlige årsaker på common rail-diesel: tett "
        "drivstoffilter, luft i systemet, svak lavtrykkspumpe, lekkasje, trykkregulator eller høytrykkspumpe. "
        "Les skinnetrykk ved tomgang og under last, og sammenlign med ønsket trykk hvis tilgjengelig.",
        "SAE J2012 (generisk) + generell dieselkunnskap",
    ),
    "rule:voltage": (
        "Systemspenning og batteri",
        "Lav spenning gir følgefeil i mange moduler, særlig U-koder (tapt kommunikasjon) og luftfjæring. "
        "Hvilespenning under ca. 12,2 V tyder på utladet batteri. Med motor i gang bør ladespenning ligge "
        "omtrent 13,5–14,8 V. Smartlading kan gi lavere verdier i perioder.",
        "Generell 12 V-bilelektrikk",
    ),
    "rule:u-codes": (
        "Kommunikasjonsfeil (U-koder)",
        "U0xxx-koder betyr at en modul mangler meldinger fra en annen. Flere samtidige U-koder peker oftere mot "
        "spenning, jord, kontakter eller CAN-ledninger enn mot én defekt modul. Lagrede U-koder etter "
        "batteribytte eller starthjelp kan være historiske.",
        "SAE J2012 + generell CAN-feilsøking",
    ),
    "rule:coolant": (
        "Kjølevæsketemperatur",
        "Normal driftstemperatur for de fleste dieselmotorer ligger omtrent 85–105 °C. Varige verdier over ca. "
        "110 °C krever stopp og kontroll av kjølesystemet. P0128 betyr at motoren bruker for lang tid på å nå "
        "driftstemperatur, ofte termostat.",
        "SAE J2012 + generell motorkunnskap",
    ),
    "rule:egr-boost": (
        "EGR og turbo",
        "P0299 (undertrykk) og P0234 (overtrykk) gjelder ladetrykk. P0401–P0403 gjelder EGR. Sjekk slanger, "
        "intercooler, vakuum- eller elektrisk aktuator og sensorer før dyre komponenter byttes.",
        "SAE J2012 (generisk)",
    ),
    "rule:manufacturer-dtc": (
        "Produsentspesifikke feilkoder",
        "Koder med andre tegn 1 eller 3 (for eksempel P1xxx, C1xxx, B1xxx) er produsentspesifikke. Betydningen "
        "må hentes fra Land Rover-dokumentasjon (SDD/TOPIx) eller et verktøy som IIDTool. DCX gjetter ikke på "
        "betydningen.",
        "SAE J2012",
    ),
}

_STOPWORDS = frozenset(
    """og i er på til for med som av at en et den det de ikke kan skal eller fra om har ved
    the a an of to and or in on for is are be with by from as at this that it not""".split()
)
_TOKEN = re.compile(r"[0-9a-zæøåA-ZÆØÅ_]+")


def tokenize(text: str) -> list[str]:
    # "P2002-00" splits into "p2002" and "00", so the base fault code is indexed on its own.
    return [t for t in _TOKEN.findall(text.lower()) if len(t) >= 2 and t not in _STOPWORDS]


@dataclass(frozen=True)
class Document:
    id: str
    title: str
    text: str
    source: str
    verification: str = "unknown"

    @property
    def verification_label(self) -> str:
        return VERIFICATION_LABELS.get(self.verification, self.verification)


@dataclass(frozen=True)
class Hit:
    score: float
    document: Document

    @property
    def source(self) -> str:
        return self.document.source

    @property
    def title(self) -> str:
        return self.document.title

    @property
    def text(self) -> str:
        return self.document.text


class KnowledgeBase:
    """Okapi BM25 (k1 = 1.5, b = 0.75) over title + text. Title tokens count twice."""

    def __init__(self, documents: list[Document], k1: float = 1.5, b: float = 0.75) -> None:
        self.documents = documents
        self.k1, self.b = k1, b
        self._tf: list[Counter[str]] = []
        self._len: list[int] = []
        df: Counter[str] = Counter()
        for doc in documents:
            tokens = tokenize(doc.title) * 2 + tokenize(doc.text)
            tf = Counter(tokens)
            self._tf.append(tf)
            self._len.append(len(tokens))
            df.update(tf.keys())
        n = max(len(documents), 1)
        self._avg = sum(self._len) / n if self._len else 0.0
        self._idf = {t: math.log(1 + (n - f + 0.5) / (f + 0.5)) for t, f in df.items()}

    def __len__(self) -> int:
        return len(self.documents)

    def search(self, query: str, k: int = 5) -> list[Hit]:
        terms = tokenize(query)
        if not terms:
            return []
        scored = []
        for i, tf in enumerate(self._tf):
            score = 0.0
            norm = self.k1 * (1 - self.b + self.b * self._len[i] / (self._avg or 1))
            for t in terms:
                f = tf.get(t)
                if f:
                    score += self._idf[t] * f * (self.k1 + 1) / (f + norm)
            if score > 0:
                scored.append(Hit(score, self.documents[i]))
        scored.sort(key=lambda h: h.score, reverse=True)
        return scored[:k]

    def get(self, doc_id: str) -> Document | None:
        return next((d for d in self.documents if d.id == doc_id), None)

    # ------------------------------------------------------------------ building

    @classmethod
    def build(cls, root: Path = ROOT) -> "KnowledgeBase":
        docs: list[Document] = []
        docs += _rule_documents()
        docs += _dtc_documents(root / "data" / "dtc_generic.json")
        docs += _pid_documents(root / "data" / "obd_pids.json")
        docs += _ecu_documents(root / "data" / "ecu_matrix.json")
        docs += _feature_documents(root / "data" / "feature_matrix.json")
        for md in sorted((root / "docs").rglob("*.md")):
            docs += markdown_documents(md, root)
        for extra in ("spec/dcx-link-v1.md", "firmware/README.md", "hardware/README.md"):
            path = root / extra
            if path.exists():
                docs += markdown_documents(path, root)
        return cls(docs)


def _rule_documents() -> list[Document]:
    return [Document(rid, title, text, source, "probable") for rid, (title, text, source) in RULE_ARTICLES.items()]


def _load(path: Path) -> dict:
    return json.loads(path.read_text(encoding="utf-8")) if path.exists() else {}


def _dtc_documents(path: Path) -> list[Document]:
    doc = _load(path)
    src = doc.get("source", "SAE J2012")
    return [
        Document(f"dtc:{c['code']}", f"{c['code']}: {c.get('description_no', '')}",
                 f"{c['code']} – {c['description']}. {c.get('description_no', '')}.", src, "standard")
        for c in doc.get("codes", [])
    ]


def _pid_documents(path: Path) -> list[Document]:
    doc = _load(path)
    out = []
    for p in doc.get("pids", []):
        text = (f"OBD mode 01 PID {p['pid']}: {p['name']} ({p['name_no']}), enhet {p['unit']}, "
                f"område {p.get('min')}–{p.get('max')}. Kilde: {p.get('source', '')}. "
                f"Støtte på bilen: {p.get('vehicle_support', 'unknown')}.")
        out.append(Document(f"pid:{p['pid']}", f"PID {p['pid']} {p['name_no']}", text,
                            p.get("source", "SAE J1979"), p.get("verification", "standard")))
    return out


def _ecu_documents(path: Path) -> list[Document]:
    doc = _load(path)
    out = []
    for m in doc.get("modules", []):
        ids = ""
        if m.get("request_id") is not None:
            ids = f" Diagnose-ID {m['request_id']:#05x}/{m.get('response_id') or 0:#05x}."
        text = (f"{m['acronym']} – {m['name']}. {m.get('purpose', '')}. Buss: {m.get('bus', '')}. "
                f"Protokoll: {m.get('diag_protocol', '')}.{ids} {m.get('notes', '')}")
        out.append(Document(f"ecu:{m['acronym']}", f"{m['acronym']} ({m['name'][:60]})", text,
                            ", ".join(m.get("sources", [])[:2]) or "data/ecu_matrix.json",
                            m.get("verification", "unknown")))
    return out


def _feature_documents(path: Path) -> list[Document]:
    doc = _load(path)
    out = []
    for f in doc.get("features", []):
        text = (f"{f['function']}. Modul: {f.get('ecu', '')}. Formål: {f.get('purpose', '')}. "
                f"DCX-støtte: {f.get('dcx_support', '')}, policynivå {f.get('policy_level', '')}. "
                f"Risiko: {f.get('risk', '')}. Forutsetninger: {', '.join(f.get('prerequisites', []))}. "
                f"{f.get('notes', '')}")
        out.append(Document(f"feature:{f['id']}", f["function"], text,
                            ", ".join(f.get("sources", [])[:2]) or "data/feature_matrix.json",
                            f.get("verification", "unknown")))
    return out


_HEADING = re.compile(r"^(#{1,3})\s+(.*)$", re.MULTILINE)
_VERIFICATION_HINTS = (("DOKUMENTERT", "documented"), ("SANNSYNLIG", "probable"),
                       ("HYPOTESE", "hypothesis"), ("UKJENT", "unknown"))


def markdown_documents(path: Path, root: Path = ROOT, max_chars: int = 1400) -> list[Document]:
    """Splits a Markdown file at headings (#, ##, ###) and long sections into ~max_chars chunks."""
    text = path.read_text(encoding="utf-8")
    rel = str(path.relative_to(root)) if path.is_relative_to(root) else path.name
    positions = [(m.start(), m.group(2).strip()) for m in _HEADING.finditer(text)] or [(0, path.stem)]
    if positions[0][0] > 0:
        positions.insert(0, (0, path.stem))
    out = []
    for i, (start, title) in enumerate(positions):
        end = positions[i + 1][0] if i + 1 < len(positions) else len(text)
        body = text[start:end].strip()
        body = _HEADING.sub("", body, count=1).strip()
        if len(body) < 40:
            continue
        upper = (title + " " + body[:400]).upper()
        verification = next((v for key, v in _VERIFICATION_HINTS if key in upper), "unknown")
        for j in range(0, len(body), max_chars):
            chunk = body[j:j + max_chars]
            out.append(Document(f"{rel}#{i}.{j // max_chars}", title, chunk, f"{rel} – {title}", verification))
    return out

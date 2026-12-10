"""Research workflow records (masterprompt §20.1): question -> hypothesis -> experiment -> observation."""
from __future__ import annotations

import json
from dataclasses import asdict, dataclass, field
from datetime import date
from pathlib import Path

EXPERIMENT_DIR = Path(__file__).resolve().parents[1] / "experiments"
ENVIRONMENTS = ("simulator", "bench", "vehicle-passive", "vehicle-read", "offline-analysis")
STATUSES = ("planned", "running", "confirmed", "refuted", "inconclusive")


@dataclass
class Experiment:
    id: str
    question: str
    hypothesis: str
    environment: str
    procedure: list[str]
    expected: str
    safety_level: str = "L0"
    status: str = "planned"
    observations: list[dict] = field(default_factory=list)
    conclusion: str = ""
    sources: list[str] = field(default_factory=list)
    created: str = field(default_factory=lambda: date.today().isoformat())

    def __post_init__(self) -> None:
        if self.environment not in ENVIRONMENTS:
            raise ValueError(f"environment must be one of {ENVIRONMENTS}")
        if self.status not in STATUSES:
            raise ValueError(f"status must be one of {STATUSES}")

    def observe(self, text: str, data_ref: str = "", when: str | None = None) -> None:
        self.observations.append({"date": when or date.today().isoformat(), "text": text, "data_ref": data_ref})

    def save(self, directory: Path = EXPERIMENT_DIR) -> Path:
        directory.mkdir(parents=True, exist_ok=True)
        path = directory / f"{self.id}.json"
        path.write_text(json.dumps(asdict(self), ensure_ascii=False, indent=2), encoding="utf-8")
        return path

    @staticmethod
    def load(path: Path) -> "Experiment":
        return Experiment(**json.loads(path.read_text(encoding="utf-8")))


def all_experiments(directory: Path = EXPERIMENT_DIR) -> list[Experiment]:
    return [Experiment.load(p) for p in sorted(directory.glob("EXP-*.json"))]

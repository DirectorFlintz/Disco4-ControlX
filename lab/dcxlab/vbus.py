"""Deterministic virtual CAN bus with simulated time (no real hardware involved)."""
from __future__ import annotations

from dataclasses import dataclass, field
from typing import Protocol

from .can import CanFrame


class Node(Protocol):
    name: str

    def on_frame(self, frame: CanFrame, bus: "VirtualBus") -> None: ...

    def tick(self, now: float, bus: "VirtualBus") -> None: ...


@dataclass
class VirtualBus:
    """Frames sent during a step are delivered to all other nodes in FIFO order.

    Time advances only through `advance()`, which makes every test reproducible.
    """

    bitrate: int = 500_000
    now: float = 0.0
    nodes: list = field(default_factory=list)
    log: list[CanFrame] = field(default_factory=list)
    _queue: list[tuple[CanFrame, object]] = field(default_factory=list)
    max_log: int = 200_000

    def attach(self, node) -> None:
        self.nodes.append(node)

    def send(self, frame: CanFrame, sender: object | None = None) -> None:
        stamped = CanFrame(frame.can_id, frame.data, self.now, frame.extended, frame.bus)
        self._queue.append((stamped, sender))

    def _deliver(self) -> None:
        guard = 0
        while self._queue:
            guard += 1
            if guard > 100_000:
                raise RuntimeError("bus storm: too many frames in one step")
            frame, sender = self._queue.pop(0)
            if len(self.log) < self.max_log:
                self.log.append(frame)
            for node in list(self.nodes):
                if node is not sender:
                    node.on_frame(frame, self)

    def advance(self, dt: float = 0.001) -> None:
        self._deliver()
        self.now += dt
        for node in list(self.nodes):
            node.tick(self.now, self)
        self._deliver()

    def run(self, seconds: float, dt: float = 0.001) -> None:
        steps = int(round(seconds / dt))
        for _ in range(steps):
            self.advance(dt)

    def frame_time_us(self, dlc: int) -> float:
        """Approximate wire time of a standard frame incl. worst-case stuffing (for load estimates)."""
        bits = 47 + 8 * dlc
        return (bits * 1.2) / self.bitrate * 1e6

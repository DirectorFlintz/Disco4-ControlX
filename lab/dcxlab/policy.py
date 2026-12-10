"""Safety policy for outgoing diagnostic requests (mirrors Swift DiagnosticPolicy and C dcx_policy).

Default deny. See docs/sikkerhetspolicy.md.
"""
from __future__ import annotations

from dataclasses import dataclass
from enum import Enum


class Target(str, Enum):
    VEHICLE = "vehicle"
    BENCH = "bench"
    SIMULATOR = "simulator"


class Level(str, Enum):
    L1_STANDARD_READ = "L1"
    L2_MANUFACTURER_READ = "L2"
    L3_SERVICE = "L3"
    BLOCKED = "BLOCKED"


OBD_READ_MODES = {0x01, 0x02, 0x03, 0x06, 0x07, 0x09, 0x0A}
DTC_READ_SUBFUNCTIONS = {0x01, 0x02, 0x03, 0x04, 0x06, 0x0A}
MAX_DIDS_PER_REQUEST = 8

L3_SERVICES = {0x04: "OBD Clear DTC", 0x14: "ClearDiagnosticInformation", 0x31: "RoutineControl",
               0x11: "ECUReset", 0x2F: "InputOutputControlByIdentifier", 0x08: "OBD control of on-board system"}
ALWAYS_BLOCKED = {0x23: "ReadMemoryByAddress", 0x3D: "WriteMemoryByAddress", 0x27: "SecurityAccess",
                  0x28: "CommunicationControl", 0x2E: "WriteDataByIdentifier", 0x34: "RequestDownload",
                  0x35: "RequestUpload", 0x36: "TransferData", 0x37: "RequestTransferExit",
                  0x85: "ControlDTCSetting", 0x29: "Authentication", 0x2C: "DynamicallyDefineDataIdentifier",
                  0x38: "RequestFileTransfer", 0x87: "LinkControl"}

OBD_FUNCTIONAL_ID = 0x7DF
OBD_PHYSICAL_IDS = range(0x7E0, 0x7E8)


@dataclass(frozen=True)
class Decision:
    allowed: bool
    level: Level
    reason: str


def classify(req: bytes) -> tuple[Level, str]:
    """Classify a request by content only (independent of target and address)."""
    if not req:
        return Level.BLOCKED, "empty request"
    sid = req[0]
    if sid in OBD_READ_MODES:
        if len(req) > 7:
            return Level.BLOCKED, "OBD request too long"
        return Level.L1_STANDARD_READ, f"OBD mode {sid:02X}"
    if sid == 0x22:
        n = len(req) - 1
        if n < 2 or n % 2 or n // 2 > MAX_DIDS_PER_REQUEST:
            return Level.BLOCKED, "malformed ReadDataByIdentifier"
        return Level.L2_MANUFACTURER_READ, "ReadDataByIdentifier"
    if sid == 0x19:
        if len(req) < 2:
            return Level.BLOCKED, "ReadDTCInformation without subfunction"
        if req[1] not in DTC_READ_SUBFUNCTIONS:
            return Level.BLOCKED, f"ReadDTCInformation subfunction {req[1]:02X} not allowed"
        return Level.L2_MANUFACTURER_READ, f"ReadDTCInformation/{req[1]:02X}"
    if sid == 0x3E:
        if req in (b"\x3e\x00", b"\x3e\x80"):
            return Level.L2_MANUFACTURER_READ, "TesterPresent"
        return Level.BLOCKED, "TesterPresent with unexpected format"
    if sid == 0x10:
        if req in (b"\x10\x01", b"\x10\x81"):
            return Level.L2_MANUFACTURER_READ, "DiagnosticSessionControl default"
        return Level.L3_SERVICE, "non-default diagnostic session"
    if sid in L3_SERVICES:
        return Level.L3_SERVICE, L3_SERVICES[sid]
    if sid in ALWAYS_BLOCKED:
        return Level.BLOCKED, ALWAYS_BLOCKED[sid]
    return Level.BLOCKED, f"unknown service 0x{sid:02X} (default deny)"


def evaluate(target: Target, tx_id: int, req: bytes, extra_verified_ids: frozenset[int] = frozenset()) -> Decision:
    level, reason = classify(req)
    if target in (Target.SIMULATOR, Target.BENCH):
        return Decision(True, level, f"{target.value}: {reason}")
    # target == VEHICLE
    if level in (Level.BLOCKED, Level.L3_SERVICE):
        return Decision(False, level, f"blocked on vehicle: {reason}")
    if tx_id == OBD_FUNCTIONAL_ID:
        if level is not Level.L1_STANDARD_READ:
            return Decision(False, level, "functional address only for OBD modes")
        return Decision(True, level, reason)
    if tx_id in OBD_PHYSICAL_IDS or tx_id in extra_verified_ids:
        return Decision(True, level, reason)
    return Decision(False, level, f"address 0x{tx_id:X} not verified")

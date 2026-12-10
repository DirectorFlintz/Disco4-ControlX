"""ISO 14229-1 (UDS) constants and read-only helpers."""
from __future__ import annotations

from dataclasses import dataclass

SERVICES = {
    0x10: "DiagnosticSessionControl", 0x11: "ECUReset", 0x14: "ClearDiagnosticInformation",
    0x19: "ReadDTCInformation", 0x22: "ReadDataByIdentifier", 0x23: "ReadMemoryByAddress",
    0x24: "ReadScalingDataByIdentifier", 0x27: "SecurityAccess", 0x28: "CommunicationControl",
    0x29: "Authentication", 0x2A: "ReadDataByPeriodicIdentifier", 0x2C: "DynamicallyDefineDataIdentifier",
    0x2E: "WriteDataByIdentifier", 0x2F: "InputOutputControlByIdentifier", 0x31: "RoutineControl",
    0x34: "RequestDownload", 0x35: "RequestUpload", 0x36: "TransferData", 0x37: "RequestTransferExit",
    0x38: "RequestFileTransfer", 0x3D: "WriteMemoryByAddress", 0x3E: "TesterPresent",
    0x85: "ControlDTCSetting", 0x86: "ResponseOnEvent", 0x87: "LinkControl",
}

NRC = {
    0x10: "generalReject", 0x11: "serviceNotSupported", 0x12: "subFunctionNotSupported",
    0x13: "incorrectMessageLengthOrInvalidFormat", 0x14: "responseTooLong", 0x21: "busyRepeatRequest",
    0x22: "conditionsNotCorrect", 0x24: "requestSequenceError", 0x25: "noResponseFromSubnetComponent",
    0x26: "failurePreventsExecutionOfRequestedAction", 0x31: "requestOutOfRange",
    0x33: "securityAccessDenied", 0x35: "invalidKey", 0x36: "exceedNumberOfAttempts",
    0x37: "requiredTimeDelayNotExpired", 0x70: "uploadDownloadNotAccepted", 0x71: "transferDataSuspended",
    0x72: "generalProgrammingFailure", 0x73: "wrongBlockSequenceCounter",
    0x78: "requestCorrectlyReceivedResponsePending", 0x7E: "subFunctionNotSupportedInActiveSession",
    0x7F: "serviceNotSupportedInActiveSession",
}

# ISO 14229-1 Annex C standardized identifiers. Whether JLR modules implement each one is
# UNKNOWN until observed (verification = "standard", vehicle_support = "unknown").
STANDARD_DIDS = {
    0xF180: "bootSoftwareIdentification",
    0xF181: "applicationSoftwareIdentification",
    0xF182: "applicationDataIdentification",
    0xF186: "activeDiagnosticSession",
    0xF187: "vehicleManufacturerSparePartNumber",
    0xF188: "vehicleManufacturerECUSoftwareNumber",
    0xF18A: "systemSupplierIdentifier",
    0xF18B: "ECUManufacturingDate",
    0xF18C: "ECUSerialNumber",
    0xF190: "VIN",
    0xF191: "vehicleManufacturerECUHardwareNumber",
    0xF192: "systemSupplierECUHardwareNumber",
    0xF194: "systemSupplierECUSoftwareNumber",
    0xF197: "systemNameOrEngineType",
}

DTC_STATUS_BITS = [
    "testFailed", "testFailedThisOperationCycle", "pendingDTC", "confirmedDTC",
    "testNotCompletedSinceLastClear", "testFailedSinceLastClear",
    "testNotCompletedThisOperationCycle", "warningIndicatorRequested",
]


@dataclass(frozen=True)
class UdsDtc:
    code: str  # e.g. "P0087-16"
    status: int

    @property
    def status_flags(self) -> list[str]:
        return [name for bit, name in enumerate(DTC_STATUS_BITS) if self.status & (1 << bit)]

    @property
    def confirmed(self) -> bool:
        return bool(self.status & 0x08)

    @property
    def active(self) -> bool:
        return bool(self.status & 0x01)


def format_uds_dtc(b0: int, b1: int, b2: int) -> str:
    from .obd import decode_dtc

    return f"{decode_dtc(b0, b1)}-{b2:02X}"


def read_did_request(*dids: int) -> bytes:
    if not dids:
        raise ValueError("at least one DID")
    return bytes([0x22]) + b"".join(d.to_bytes(2, "big") for d in dids)


def read_dtc_by_status_request(mask: int = 0xFF) -> bytes:
    return bytes([0x19, 0x02, mask & 0xFF])


def is_negative(resp: bytes) -> bool:
    return len(resp) >= 3 and resp[0] == 0x7F


def describe_negative(resp: bytes) -> str:
    sid, nrc = resp[1], resp[2]
    return f"{SERVICES.get(sid, f'0x{sid:02X}')}: {NRC.get(nrc, f'NRC 0x{nrc:02X}')}"


def parse_dtc_by_status(resp: bytes) -> tuple[int, list[UdsDtc]]:
    """Parse 0x59 0x02 response -> (availability mask, DTC list)."""
    if len(resp) < 3 or resp[0] != 0x59 or resp[1] != 0x02:
        raise ValueError("not a ReadDTCInformation/0x02 response")
    body = resp[3:]
    if len(body) % 4:
        raise ValueError("DTC records must be 4 bytes")
    dtcs = [UdsDtc(format_uds_dtc(body[i], body[i + 1], body[i + 2]), body[i + 3]) for i in range(0, len(body), 4)]
    return resp[2], dtcs


def parse_read_did(resp: bytes, did_lengths: dict[int, int] | None = None) -> dict[int, bytes]:
    """Parse 0x62 response. With one DID the rest of the payload is its value."""
    if len(resp) < 3 or resp[0] != 0x62:
        raise ValueError("not a ReadDataByIdentifier response")
    if not did_lengths:
        return {int.from_bytes(resp[1:3], "big"): bytes(resp[3:])}
    out, i = {}, 1
    while i < len(resp):
        did = int.from_bytes(resp[i : i + 2], "big")
        n = did_lengths[did]
        out[did] = bytes(resp[i + 2 : i + 2 + n])
        i += 2 + n
    return out

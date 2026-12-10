#include "dcx_policy.h"

static bool in_set(uint8_t v, const uint8_t *set, size_t n)
{
    for (size_t i = 0; i < n; i++) {
        if (set[i] == v) return true;
    }
    return false;
}

static const uint8_t OBD_READ_MODES[] = {0x01, 0x02, 0x03, 0x06, 0x07, 0x09, 0x0A};
static const uint8_t DTC_READ_SUBFUNCTIONS[] = {0x01, 0x02, 0x03, 0x04, 0x06, 0x0A};
static const uint8_t L3_SERVICES[] = {0x04, 0x14, 0x31, 0x11, 0x2F, 0x08};

dcx_level_t dcx_policy_classify(const uint8_t *req, size_t len, const char **reason)
{
    const char *dummy;
    if (!reason) reason = &dummy;
    if (len == 0) {
        *reason = "empty request";
        return DCX_LEVEL_BLOCKED;
    }
    uint8_t sid = req[0];
    if (in_set(sid, OBD_READ_MODES, sizeof OBD_READ_MODES)) {
        if (len > 7) {
            *reason = "OBD request too long";
            return DCX_LEVEL_BLOCKED;
        }
        *reason = "OBD read mode";
        return DCX_LEVEL_L1;
    }
    if (sid == 0x22) {
        size_t n = len - 1;
        if (n < 2 || (n % 2) != 0 || n / 2 > DCX_MAX_DIDS_PER_REQUEST) {
            *reason = "malformed ReadDataByIdentifier";
            return DCX_LEVEL_BLOCKED;
        }
        *reason = "ReadDataByIdentifier";
        return DCX_LEVEL_L2;
    }
    if (sid == 0x19) {
        if (len < 2) {
            *reason = "ReadDTCInformation without subfunction";
            return DCX_LEVEL_BLOCKED;
        }
        if (!in_set(req[1], DTC_READ_SUBFUNCTIONS, sizeof DTC_READ_SUBFUNCTIONS)) {
            *reason = "ReadDTCInformation subfunction not allowed";
            return DCX_LEVEL_BLOCKED;
        }
        *reason = "ReadDTCInformation";
        return DCX_LEVEL_L2;
    }
    if (sid == 0x3E) {
        if (len == 2 && (req[1] == 0x00 || req[1] == 0x80)) {
            *reason = "TesterPresent";
            return DCX_LEVEL_L2;
        }
        *reason = "TesterPresent with unexpected format";
        return DCX_LEVEL_BLOCKED;
    }
    if (sid == 0x10) {
        if (len == 2 && (req[1] == 0x01 || req[1] == 0x81)) {
            *reason = "DiagnosticSessionControl default";
            return DCX_LEVEL_L2;
        }
        *reason = "non-default diagnostic session";
        return DCX_LEVEL_L3;
    }
    if (in_set(sid, L3_SERVICES, sizeof L3_SERVICES)) {
        *reason = "service operation (L3)";
        return DCX_LEVEL_L3;
    }
    /* Everything else, including 0x23, 0x27, 0x28, 0x2E, 0x34-0x38, 0x3D, 0x85, 0x87, is blocked. */
    *reason = "blocked service (default deny)";
    return DCX_LEVEL_BLOCKED;
}

dcx_decision_t dcx_policy_evaluate(dcx_target_t target, uint32_t tx_id, const uint8_t *req, size_t len,
                                   const uint32_t *extra_verified_ids, size_t n_extra)
{
    const char *reason;
    dcx_level_t level = dcx_policy_classify(req, len, &reason);
    if (target == DCX_TARGET_SIMULATOR || target == DCX_TARGET_BENCH) {
        return (dcx_decision_t){true, level, reason};
    }
    if (level == DCX_LEVEL_BLOCKED || level == DCX_LEVEL_L3) {
        return (dcx_decision_t){false, level, reason};
    }
    if (tx_id == DCX_OBD_FUNCTIONAL_ID) {
        if (level != DCX_LEVEL_L1) {
            return (dcx_decision_t){false, level, "functional address only for OBD modes"};
        }
        return (dcx_decision_t){true, level, reason};
    }
    if (tx_id >= 0x7E0 && tx_id <= 0x7E7) return (dcx_decision_t){true, level, reason};
    for (size_t i = 0; i < n_extra; i++) {
        if (extra_verified_ids[i] == tx_id) return (dcx_decision_t){true, level, reason};
    }
    return (dcx_decision_t){false, level, "address not verified"};
}

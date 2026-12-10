/*
 * Safety policy for outgoing diagnostic requests. Default deny.
 * Mirrors lab/dcxlab/policy.py and DCXCore DiagnosticPolicy; verified by spec/test-vectors/policy_v1.json.
 */
#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum { DCX_TARGET_VEHICLE = 0, DCX_TARGET_BENCH = 1, DCX_TARGET_SIMULATOR = 2 } dcx_target_t;
typedef enum { DCX_LEVEL_L1 = 1, DCX_LEVEL_L2 = 2, DCX_LEVEL_L3 = 3, DCX_LEVEL_BLOCKED = 9 } dcx_level_t;

typedef struct {
    bool allowed;
    dcx_level_t level;
    const char *reason; /* static string */
} dcx_decision_t;

#define DCX_OBD_FUNCTIONAL_ID 0x7DFu
#define DCX_MAX_DIDS_PER_REQUEST 8

dcx_level_t dcx_policy_classify(const uint8_t *req, size_t len, const char **reason);
dcx_decision_t dcx_policy_evaluate(dcx_target_t target, uint32_t tx_id, const uint8_t *req, size_t len,
                                   const uint32_t *extra_verified_ids, size_t n_extra);

#ifdef __cplusplus
}
#endif

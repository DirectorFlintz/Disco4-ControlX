/*
 * Policy v2: owner-approved control of comfort functions through the car's own switch requests.
 * Mirrors lab/dcxlab/control_policy.py (reference) and DCXCore ControlPolicy; verified by
 * spec/test-vectors/control_policy_v2.json, control_frames_v2.json and signal_decode.json.
 *
 * The catalog is compiled in (dcx_control_catalog.c, generated from data/control_catalog.json).
 * The phone sends only a catalog key; the gateway judges every precondition from its own
 * measurements of the bus and builds the CAN frame itself.
 */
#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "dcx_control_catalog.h"
#include "dcx_policy.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef enum { DCX_CAN_HS = 0, DCX_CAN_MS = 1, DCX_CAN_OTHER = 0xFF } dcx_can_bus_t;
typedef enum { DCX_FACT_UNKNOWN = -1, DCX_FACT_NO = 0, DCX_FACT_YES = 1 } dcx_fact_t;
typedef enum {
    DCX_VER_UNKNOWN = 0,
    DCX_VER_HYPOTHESIS,
    DCX_VER_PROBABLE,
    DCX_VER_VERIFIED,
    DCX_VER_DOCUMENTED,
    DCX_VER_STANDARD,
    DCX_VER_SIMULATED,
} dcx_verification_t;

/* A recorded switch-request frame. */
typedef struct {
    uint8_t bus; /* dcx_can_bus_t */
    uint32_t can_id;
    const uint8_t *data;
    uint8_t len;
    uint8_t repeat;
    uint16_t interval_ms;
    int8_t counter_or_checksum; /* dcx_fact_t, measured in the recording */
    int8_t other_sender;        /* dcx_fact_t, measured in the recording */
} dcx_control_frame_t;

/* Bit position of a broadcast signal (same meaning as signals.Layout in the lab). */
typedef struct {
    uint8_t bus;
    uint32_t can_id;
    uint8_t byte;
    uint8_t bit;
    uint8_t length;
    bool little_endian;
    bool is_signed;
    double scale;
    double offset;
} dcx_signal_layout_t;

typedef struct {
    const char *id;
    const dcx_signal_layout_t *simulator;
    const dcx_signal_layout_t *vehicle; /* NULL until found on the car */
    uint8_t vehicle_verification;       /* dcx_verification_t */
} dcx_signal_def_t;

typedef struct {
    const char *id;
    const char *kind;   /* "action" or "automation" */
    const char *method; /* only "driver_request" is implemented */
    const char *status;
    uint8_t status_rank; /* 3 = vehicle_verified, 2 = bench_verified */
    const char *const *preconditions;
    uint8_t n_preconditions;
    int8_t readback; /* dcx_signal_id_t or -1 */
    const dcx_control_frame_t *simulator_frame;
    const dcx_control_frame_t *vehicle_frame;
} dcx_control_def_t;

extern const dcx_signal_def_t DCX_SIGNALS[DCX_SIGNAL_COUNT];
extern const dcx_control_def_t DCX_CONTROLS[DCX_CONTROL_COUNT];
extern const char *const DCX_REFUSED_CONTROLS[DCX_REFUSED_COUNT];

typedef struct {
    bool present;
    double value;
    uint8_t verification; /* dcx_verification_t */
} dcx_signal_value_t;

typedef struct {
    dcx_signal_value_t v[DCX_SIGNAL_COUNT];
} dcx_signal_state_t;

typedef struct {
    bool sent;
    uint32_t at_ms;
} dcx_control_last_t;

#define DCX_CONFIRM_OUTDOORS 0x01u
#define DCX_CONTROL_MIN_REPEAT_MS 2000u /* same control at most once per 2 s */
#define DCX_SIGNAL_MAX_AGE_MS 1000u     /* older measurements count as not measured */
#define DCX_CONTROL_MAX_FAILED 6
#define DCX_CONTROL_TEXT_LEN 80

typedef struct {
    bool allowed;
    char reason[DCX_CONTROL_TEXT_LEN];
    uint8_t n_failed;
    char failed[DCX_CONTROL_MAX_FAILED][DCX_CONTROL_TEXT_LEN];
} dcx_control_decision_t;

const char *dcx_verification_name(uint8_t verification);
uint8_t dcx_verification_from_name(const char *name); /* DCX_VER_UNKNOWN for unknown names */
const char *dcx_target_name(dcx_target_t target);
bool dcx_signal_trusted(dcx_target_t target, uint8_t verification);

/* Catalog entry and its index, or NULL. */
const dcx_control_def_t *dcx_control_find(const char *id, size_t *index);
/* Frame the gateway would send for this control and target (simulator frame for the simulator). */
const dcx_control_frame_t *dcx_control_frame_for(const dcx_control_def_t *c, dcx_target_t target);
/* Layout the gateway decodes a signal with: simulator layouts only for the simulator target. */
const dcx_signal_layout_t *dcx_signal_layout_for(size_t signal, dcx_target_t target);

/* Decode one signal; false if the frame is too short. */
bool dcx_signal_decode(const dcx_signal_layout_t *l, const uint8_t *data, uint8_t dlc, double *out);

/* Why the frame may not be sent (static string), or NULL. real = vehicle or bench target. */
const char *dcx_control_check_frame(const dcx_control_frame_t *f, bool real);

/* Full policy v2 decision. last_sent has DCX_CONTROL_COUNT entries (index from dcx_control_find) or is NULL. */
void dcx_control_evaluate(const char *control_id, dcx_target_t target, const dcx_signal_state_t *state, bool confirmed,
                          uint8_t confirmations, uint32_t now_ms, const dcx_control_last_t *last_sent,
                          dcx_control_decision_t *out);

/* "reason: failed1; failed2" (same text as control_policy.result_message). Returns length written. */
size_t dcx_control_message(const dcx_control_decision_t *d, char *out, size_t cap);

#ifdef __cplusplus
}
#endif

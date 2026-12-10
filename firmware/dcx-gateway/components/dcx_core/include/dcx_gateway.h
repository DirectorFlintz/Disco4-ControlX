/*
 * DCX gateway protocol state machine (hardware independent).
 *
 * The ESP32 firmware feeds it BLE writes, received CAN frames and a periodic poll from ONE task.
 * Safety rules enforced here, before any CAN transmission:
 *   - nothing is transmitted unless the client is authenticated and the mode is DIAG_READ;
 *   - every request passes dcx_policy_evaluate() with the build's target (vehicle by default);
 *   - on the vehicle target, diagnostics run only on bus 0 (HS-CAN) and only while the bus is awake;
 *   - a CONTROL_REQUEST carries only a catalog key; dcx_control_evaluate() (policy v2) judges it against the
 *     compiled-in catalog and the gateway's own fresh bus measurements, then the gateway builds the frame.
 */
#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "dcx_control.h"
#include "dcx_isotp.h"
#include "dcx_link.h"
#include "dcx_policy.h"

#ifdef __cplusplus
extern "C" {
#endif

#ifndef DCX_LOG_CAPACITY
#define DCX_LOG_CAPACITY 4096 /* RAM ring buffer, records */
#endif
#define DCX_MAX_FILTERS 16
#define DCX_PENDING_MAX 32
#define DCX_BUS_IDLE_MS 2000 /* no frame seen for this long = bus asleep, never transmit */
#define DCX_STATUS_PERIOD_MS 1000
#define DCX_FLUSH_PERIOD_MS 20
#define DCX_AUTH_MAX_FAILURES 5
#define DCX_AUTH_LOCKOUT_MS 30000

typedef struct {
    void (*send)(void *ctx, const uint8_t *raw, size_t len); /* one encoded frame to the phone */
    bool (*can_tx)(void *ctx, uint8_t bus, uint32_t id, const uint8_t data[8], uint8_t dlc);
    bool (*apply_mode)(void *ctx, dcx_mode_t mode); /* CAN controller: listen-only unless DIAG_READ */
    void (*random)(void *ctx, uint8_t *out, size_t n);
    uint32_t (*now_ms)(void *ctx);
    void (*fill_status)(void *ctx, dcx_status_t *s); /* battery, temperature, controller error counters */
    void *ctx;
} dcx_gw_platform_t;

typedef struct {
    dcx_can_record_t rec[DCX_LOG_CAPACITY];
    uint32_t total; /* records ever appended; absolute index of the next record */
    uint32_t count; /* records currently held */
} dcx_log_t;

typedef struct {
    dcx_gw_platform_t p;
    uint8_t psk[32];
    bool psk_valid;
    dcx_target_t target;
    const char *firmware;
    uint32_t caps;
    size_t max_payload;

    bool connected;
    bool authenticated;
    uint8_t mode;
    uint16_t seq;
    uint8_t client_nonce[DCX_NONCE_LEN];
    uint8_t gw_nonce[DCX_NONCE_LEN];
    bool have_nonce;
    uint8_t auth_failures;
    uint32_t auth_locked_until;

    dcx_reasm_t reasm;
    struct {
        uint32_t id;
        uint32_t mask;
    } filters[DCX_MAX_FILTERS];
    uint8_t n_filters;

    dcx_can_record_t pending[DCX_PENDING_MAX];
    uint8_t n_pending;
    uint32_t pending_since;
    uint32_t last_status_ms;
    uint32_t last_can_rx_ms;
    bool seen_can;

    uint32_t rx_frames;
    uint32_t tx_frames;
    uint32_t dropped;

    dcx_isotp_t isotp;
    bool diag_active;
    uint16_t diag_corr;
    uint8_t diag_bus;

    /* policy v2: latest decoded value of each catalog signal, measured by this gateway */
    dcx_signal_value_t sig[DCX_SIGNAL_COUNT];
    uint32_t sig_at_ms[DCX_SIGNAL_COUNT];
    uint32_t last_confirm; /* highest confirmation counter accepted this session */
    dcx_control_last_t ctl_last[DCX_CONTROL_COUNT];
    bool ctl_active;
    uint16_t ctl_corr;
    size_t ctl_index;
    const dcx_control_frame_t *ctl_frame;
    uint8_t ctl_left;
    uint32_t ctl_next_ms;

    dcx_log_t log;
} dcx_gateway_t;

/* psk may be NULL: then every AUTH fails until a key is provisioned. */
void dcx_gw_init(dcx_gateway_t *gw, const dcx_gw_platform_t *p, const uint8_t *psk, dcx_target_t target,
                 const char *firmware, uint32_t caps);
void dcx_gw_set_mtu(dcx_gateway_t *gw, uint16_t att_mtu);
void dcx_gw_on_connect(dcx_gateway_t *gw);
void dcx_gw_on_disconnect(dcx_gateway_t *gw);
void dcx_gw_receive(dcx_gateway_t *gw, const uint8_t *raw, size_t len);
void dcx_gw_on_can(dcx_gateway_t *gw, const dcx_can_record_t *rec);
void dcx_gw_poll(dcx_gateway_t *gw);

#ifdef __cplusplus
}
#endif

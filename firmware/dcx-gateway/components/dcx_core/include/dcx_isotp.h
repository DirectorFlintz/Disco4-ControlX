/*
 * ISO 15765-2 (ISO-TP) client for classic CAN: one diagnostic transaction at a time.
 * Hardware independent: CAN transmission and responses go through dcx_isotp_io_t callbacks.
 */
#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define DCX_ISOTP_PAD 0xAA
#define DCX_ISOTP_MAX 4095
#define DCX_ISOTP_REQ_MAX 256
#ifndef DCX_ISOTP_SLOTS
#define DCX_ISOTP_SLOTS 8 /* one per responder in a functional (0x7DF) request: 0x7E8..0x7EF */
#endif
#define DCX_ISOTP_N_BS_MS 1000   /* wait for flow control */
#define DCX_ISOTP_P2STAR_MS 5000 /* after 0x7F xx 0x78 (response pending) */

typedef struct {
    bool (*can_tx)(void *ctx, uint32_t id, const uint8_t data[8]);
    void (*on_response)(void *ctx, uint32_t rx_id, const uint8_t *payload, size_t len);
    void *ctx;
} dcx_isotp_io_t;

typedef enum { DCX_ISOTP_IDLE = 0, DCX_ISOTP_BUSY, DCX_ISOTP_DONE } dcx_isotp_state_t;

typedef enum {
    DCX_ISOTP_OK = 0,
    DCX_ISOTP_ERR_TX = 1,       /* CAN transmit failed */
    DCX_ISOTP_ERR_FC = 2,       /* flow control timeout or overflow */
    DCX_ISOTP_ERR_SEQUENCE = 3, /* bad consecutive frame sequence */
} dcx_isotp_error_t;

typedef struct {
    uint32_t rx_id;
    bool active;
    bool done;
    size_t expected;
    size_t len;
    uint8_t next_sn;
    uint8_t buf[DCX_ISOTP_MAX];
} dcx_isotp_slot_t;

typedef struct {
    dcx_isotp_io_t io;
    dcx_isotp_state_t state;
    dcx_isotp_error_t error;
    uint32_t tx_id;
    uint32_t rx_lo;
    uint32_t rx_hi;
    bool functional;
    uint8_t req[DCX_ISOTP_REQ_MAX];
    size_t req_len;
    size_t tx_off;
    uint8_t tx_sn;
    bool wait_fc;
    uint8_t bs_left;
    bool bs_unlimited;
    uint8_t stmin_ms;
    uint32_t next_cf_ms;
    uint32_t fc_deadline;
    uint32_t deadline;
    uint8_t responses;
    dcx_isotp_slot_t slots[DCX_ISOTP_SLOTS];
} dcx_isotp_t;

void dcx_isotp_init(dcx_isotp_t *t, const dcx_isotp_io_t *io);
/* Starts a transaction. rx_lo..rx_hi is the accepted response ID range (equal for physical requests).
 * Returns 0 or a dcx_isotp_error_t. */
int dcx_isotp_start(dcx_isotp_t *t, uint32_t tx_id, uint32_t rx_lo, uint32_t rx_hi, const uint8_t *req, size_t len,
                    uint16_t timeout_ms, uint32_t now_ms);
void dcx_isotp_on_frame(dcx_isotp_t *t, uint32_t id, const uint8_t *data, uint8_t dlc, uint32_t now_ms);
dcx_isotp_state_t dcx_isotp_poll(dcx_isotp_t *t, uint32_t now_ms);
void dcx_isotp_abort(dcx_isotp_t *t);

#ifdef __cplusplus
}
#endif

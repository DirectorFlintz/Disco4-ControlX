/*
 * DCX Link Protocol v1 - portable C implementation (see spec/dcx-link-v1.md).
 * Must stay byte-identical with lab/dcxlab/link.py (reference) and DCXCore (Swift).
 */
#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define DCX_MAGIC 0xDC
#define DCX_VERSION 1
#define DCX_HEADER_LEN 14
#define DCX_CRC_LEN 2
#define DCX_OVERHEAD (DCX_HEADER_LEN + DCX_CRC_LEN)
#define DCX_MAX_MESSAGE_LEN (16 * 1024)
#define DCX_MAX_FRAGMENTS 255
#define DCX_AUTH_MAC_LEN 16
#define DCX_NONCE_LEN 16
/* Largest single frame payload the firmware builds (ATT MTU 512 - 3 - 16). */
#define DCX_MAX_FRAME_PAYLOAD 493
/* Inbound (phone -> gateway) messages are small; cap reassembly to save RAM. */
#ifndef DCX_RX_MAX
#define DCX_RX_MAX 1024
#endif

typedef enum {
    DCX_MSG_HELLO = 0x01,
    DCX_MSG_HELLO_ACK = 0x02,
    DCX_MSG_AUTH = 0x03,
    DCX_MSG_AUTH_RESULT = 0x04,
    DCX_MSG_MODE_SET = 0x10,
    DCX_MSG_MODE_STATE = 0x11,
    DCX_MSG_CAN_FRAMES = 0x20,
    DCX_MSG_FILTER_SET = 0x21,
    DCX_MSG_DIAG_REQUEST = 0x30,
    DCX_MSG_DIAG_RESPONSE = 0x31,
    DCX_MSG_STATUS = 0x40,
    DCX_MSG_LOG_SYNC_REQUEST = 0x50,
    DCX_MSG_LOG_CHUNK = 0x51,
    DCX_MSG_LOG_SYNC_DONE = 0x52,
    DCX_MSG_CONTROL_REQUEST = 0x60,
    DCX_MSG_CONTROL_RESULT = 0x61,
    DCX_MSG_ACK = 0x7E,
    DCX_MSG_ERROR = 0x7F,
} dcx_msg_type_t;

enum {
    DCX_FLAG_FRAG = 0x01,
    DCX_FLAG_LAST = 0x02,
    DCX_FLAG_ACK_REQ = 0x04,
    DCX_FLAG_MAC = 0x08,
};

typedef enum { DCX_MODE_IDLE = 0, DCX_MODE_PASSIVE = 1, DCX_MODE_DIAG_READ = 2 } dcx_mode_t;

typedef enum {
    DCX_DIAG_OK = 0,
    DCX_DIAG_TIMEOUT = 1,
    DCX_DIAG_NEGATIVE = 2,
    DCX_DIAG_POLICY_REJECTED = 3,
    DCX_DIAG_BUS_ERROR = 4,
    DCX_DIAG_NOT_AUTHENTICATED = 5,
    DCX_DIAG_WRONG_MODE = 6,
} dcx_diag_status_t;

typedef enum {
    DCX_CONTROL_SENT = 0,
    DCX_CONTROL_POLICY_REJECTED = 1,
    DCX_CONTROL_PRECONDITION_FAILED = 2,
    DCX_CONTROL_WRONG_MODE = 3,
    DCX_CONTROL_BUS_ERROR = 4,
} dcx_control_status_t;

#define DCX_CONTROL_ID_MAX 32
#define DCX_READBACK_UNKNOWN INT32_MIN

typedef enum {
    DCX_ERR_BAD_FRAME = 0x0001,
    DCX_ERR_UNSUPPORTED_TYPE = 0x0002,
    DCX_ERR_NOT_AUTHENTICATED = 0x0003,
    DCX_ERR_AUTH_FAILED = 0x0004,
    DCX_ERR_REASSEMBLY_OVERFLOW = 0x0005,
    DCX_ERR_BUSY = 0x0006,
    DCX_ERR_INVALID_PAYLOAD = 0x0007,
} dcx_error_code_t;

enum {
    DCX_CAP_PASSIVE_CAPTURE = 1u << 0,
    DCX_CAP_DIAG_READ = 1u << 1,
    DCX_CAP_LOG_STORAGE = 1u << 2,
    DCX_CAP_BATTERY_MONITOR = 1u << 3,
    DCX_CAP_DUAL_BUS = 1u << 4,
    DCX_CAP_SIMULATOR = 1u << 5,
    DCX_CAP_CONTROL = 1u << 6,
};

/* Little-endian helpers. */
static inline void dcx_put_u16(uint8_t *p, uint16_t v) { p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); }
static inline void dcx_put_u32(uint8_t *p, uint32_t v)
{
    p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); p[2] = (uint8_t)(v >> 16); p[3] = (uint8_t)(v >> 24);
}
static inline uint16_t dcx_get_u16(const uint8_t *p) { return (uint16_t)(p[0] | (p[1] << 8)); }
static inline uint32_t dcx_get_u32(const uint8_t *p)
{
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

uint16_t dcx_crc16(const uint8_t *data, size_t len, uint16_t crc);

typedef struct {
    uint8_t type;
    uint8_t flags;
    uint16_t seq;
    uint32_t timestamp_ms;
    uint8_t frag_index;
    uint8_t frag_count;
    const uint8_t *payload; /* points into the decoded buffer */
    uint16_t payload_len;
} dcx_frame_t;

/* Encode one frame into out. Returns bytes written, or 0 if cap is too small. */
size_t dcx_frame_encode(const dcx_frame_t *f, uint8_t *out, size_t cap);

/* Decode one frame. Returns 0 on success or a dcx_error_code_t. */
int dcx_frame_decode(const uint8_t *raw, size_t len, dcx_frame_t *out);

typedef void (*dcx_sink_fn)(void *ctx, const uint8_t *raw, size_t len);

/* Split a message into frames and pass each encoded frame to sink.
 * Returns 0 on success or a dcx_error_code_t. max_payload is capped at DCX_MAX_FRAME_PAYLOAD. */
int dcx_fragment(uint8_t type, uint16_t seq, uint32_t ts, const uint8_t *payload, size_t len,
                 size_t max_payload, uint8_t extra_flags, dcx_sink_fn sink, void *ctx);

static inline size_t dcx_max_payload_for_mtu(uint16_t att_mtu)
{
    if (att_mtu < 3 + DCX_OVERHEAD + 1) return 0;
    size_t usable = (size_t)att_mtu - 3 - DCX_OVERHEAD;
    return usable > DCX_MAX_FRAME_PAYLOAD ? DCX_MAX_FRAME_PAYLOAD : usable;
}

typedef struct {
    uint8_t type;
    uint8_t flags;
    uint16_t seq;
    uint32_t timestamp_ms;
    const uint8_t *payload;
    size_t payload_len;
} dcx_message_t;

typedef struct {
    uint8_t buf[DCX_RX_MAX];
    size_t len;
    uint8_t type;
    uint16_t seq;
    uint8_t count;
    uint8_t next;
    bool active;
} dcx_reasm_t;

void dcx_reasm_reset(dcx_reasm_t *r);
/* Returns 1 when a message is complete (out filled), 0 when waiting for more fragments,
 * or a negative dcx_error_code_t. A complete single-frame message points into raw. */
int dcx_reasm_feed(dcx_reasm_t *r, const uint8_t *raw, size_t len, dcx_message_t *out);

/* ---------------------------------------------------------------- payload codecs */

int dcx_decode_hello(const uint8_t *p, size_t len, uint8_t *proto_ver, uint8_t nonce[DCX_NONCE_LEN]);
size_t dcx_encode_hello_ack(uint8_t proto_ver, uint32_t caps, const uint8_t gw_nonce[DCX_NONCE_LEN], uint8_t mode,
                            const char *firmware, uint8_t *out, size_t cap);

typedef struct {
    uint16_t corr;
    uint8_t bus;
    uint32_t tx_id;
    uint32_t rx_id;
    uint16_t timeout_ms;
    const uint8_t *request;
    size_t request_len;
} dcx_diag_request_t;

int dcx_decode_diag_request(const uint8_t *p, size_t len, dcx_diag_request_t *out);
size_t dcx_encode_diag_response(uint16_t corr, uint8_t status, uint32_t rx_id, const uint8_t *resp, size_t resp_len,
                                uint8_t *out, size_t cap);

typedef struct {
    uint32_t ts_us;
    uint32_t can_id;
    bool extended;
    uint8_t bus;
    uint8_t dlc;
    uint8_t data[8];
} dcx_can_record_t;

#define DCX_CAN_RECORD_MAX 18
size_t dcx_encode_can_record(const dcx_can_record_t *r, uint8_t *out);

typedef struct {
    uint16_t battery_mv;
    uint8_t mode;
    uint8_t bus_state;
    uint32_t rx_frames;
    uint32_t tx_frames;
    uint16_t rx_errors;
    uint16_t tx_errors;
    uint8_t buffer_pct;
    int8_t temp_c;
    uint32_t uptime_s;
    uint32_t log_records;
} dcx_status_t;

#define DCX_STATUS_LEN 26
size_t dcx_encode_status(const dcx_status_t *s, uint8_t out[DCX_STATUS_LEN]);
size_t dcx_encode_error(uint16_t code, const char *msg, uint8_t *out, size_t cap);

/* CONTROL_REQUEST: corr u16, confirm u32, confirmations u8, id_len u8, id[id_len] (printable ASCII). */
typedef struct {
    uint16_t corr;
    uint32_t confirm;
    uint8_t confirmations;
    char control_id[DCX_CONTROL_ID_MAX + 1];
} dcx_control_request_t;

int dcx_decode_control_request(const uint8_t *p, size_t len, dcx_control_request_t *out);
/* CONTROL_RESULT: corr u16, status u8, readback i32 (value x1000), msg[...] UTF-8 (truncated to fit). */
size_t dcx_encode_control_result(uint16_t corr, uint8_t status, int32_t readback, const char *msg, uint8_t *out,
                                 size_t cap);

/* HMAC-SHA256(psk, "DCX1" || client_nonce || gw_nonce) truncated to 16 bytes. */
void dcx_auth_mac(const uint8_t *psk, size_t psk_len, const uint8_t cn[DCX_NONCE_LEN],
                  const uint8_t gn[DCX_NONCE_LEN], uint8_t mac[DCX_AUTH_MAC_LEN]);
/* Constant-time comparison. */
bool dcx_ct_equal(const uint8_t *a, const uint8_t *b, size_t len);

#ifdef __cplusplus
}
#endif

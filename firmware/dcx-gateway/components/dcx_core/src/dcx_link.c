#include "dcx_link.h"

#include <string.h>

#include "dcx_sha256.h"

uint16_t dcx_crc16(const uint8_t *data, size_t len, uint16_t crc)
{
    for (size_t i = 0; i < len; i++) {
        crc ^= (uint16_t)data[i] << 8;
        for (int b = 0; b < 8; b++) {
            crc = (crc & 0x8000) ? (uint16_t)((crc << 1) ^ 0x1021) : (uint16_t)(crc << 1);
        }
    }
    return crc;
}

size_t dcx_frame_encode(const dcx_frame_t *f, uint8_t *out, size_t cap)
{
    size_t total = DCX_OVERHEAD + (size_t)f->payload_len;
    if (cap < total) return 0;
    out[0] = DCX_MAGIC;
    out[1] = DCX_VERSION;
    out[2] = f->type;
    out[3] = f->flags;
    dcx_put_u16(out + 4, f->seq);
    dcx_put_u32(out + 6, f->timestamp_ms);
    out[10] = f->frag_index;
    out[11] = f->frag_count;
    dcx_put_u16(out + 12, f->payload_len);
    if (f->payload_len) memcpy(out + DCX_HEADER_LEN, f->payload, f->payload_len);
    uint16_t crc = dcx_crc16(out, DCX_HEADER_LEN + f->payload_len, 0xFFFF);
    dcx_put_u16(out + DCX_HEADER_LEN + f->payload_len, crc);
    return total;
}

int dcx_frame_decode(const uint8_t *raw, size_t len, dcx_frame_t *out)
{
    if (len < DCX_OVERHEAD) return DCX_ERR_BAD_FRAME;
    if (raw[0] != DCX_MAGIC || raw[1] != DCX_VERSION) return DCX_ERR_BAD_FRAME;
    uint16_t plen = dcx_get_u16(raw + 12);
    if (len != (size_t)DCX_OVERHEAD + plen) return DCX_ERR_BAD_FRAME;
    uint16_t crc = dcx_get_u16(raw + DCX_HEADER_LEN + plen);
    if (crc != dcx_crc16(raw, DCX_HEADER_LEN + plen, 0xFFFF)) return DCX_ERR_BAD_FRAME;
    uint8_t idx = raw[10], cnt = raw[11];
    if (cnt == 0 || idx >= cnt) return DCX_ERR_BAD_FRAME;
    out->type = raw[2];
    out->flags = raw[3];
    out->seq = dcx_get_u16(raw + 4);
    out->timestamp_ms = dcx_get_u32(raw + 6);
    out->frag_index = idx;
    out->frag_count = cnt;
    out->payload = raw + DCX_HEADER_LEN;
    out->payload_len = plen;
    return 0;
}

int dcx_fragment(uint8_t type, uint16_t seq, uint32_t ts, const uint8_t *payload, size_t len,
                 size_t max_payload, uint8_t extra_flags, dcx_sink_fn sink, void *ctx)
{
    if (len > DCX_MAX_MESSAGE_LEN) return DCX_ERR_INVALID_PAYLOAD;
    if (max_payload < 1) return DCX_ERR_INVALID_PAYLOAD;
    if (max_payload > DCX_MAX_FRAME_PAYLOAD) max_payload = DCX_MAX_FRAME_PAYLOAD;
    size_t count = len == 0 ? 1 : (len + max_payload - 1) / max_payload;
    if (count > DCX_MAX_FRAGMENTS) return DCX_ERR_INVALID_PAYLOAD;
    uint8_t buf[DCX_OVERHEAD + DCX_MAX_FRAME_PAYLOAD];
    for (size_t i = 0; i < count; i++) {
        size_t off = i * max_payload;
        size_t chunk = len - off < max_payload ? len - off : max_payload;
        uint8_t flags = extra_flags;
        if (count > 1) {
            flags |= DCX_FLAG_FRAG;
            if (i == count - 1) flags |= DCX_FLAG_LAST;
        }
        dcx_frame_t f = {
            .type = type, .flags = flags, .seq = seq, .timestamp_ms = ts,
            .frag_index = (uint8_t)i, .frag_count = (uint8_t)count,
            .payload = payload ? payload + off : NULL, .payload_len = (uint16_t)chunk,
        };
        size_t n = dcx_frame_encode(&f, buf, sizeof buf);
        if (n == 0) return DCX_ERR_INVALID_PAYLOAD;
        sink(ctx, buf, n);
    }
    return 0;
}

void dcx_reasm_reset(dcx_reasm_t *r)
{
    r->len = 0;
    r->active = false;
    r->next = 0;
    r->count = 0;
}

int dcx_reasm_feed(dcx_reasm_t *r, const uint8_t *raw, size_t len, dcx_message_t *out)
{
    dcx_frame_t f;
    int err = dcx_frame_decode(raw, len, &f);
    if (err) return -err;
    if (f.frag_count == 1) {
        dcx_reasm_reset(r);
        *out = (dcx_message_t){f.type, f.flags, f.seq, f.timestamp_ms, f.payload, f.payload_len};
        return 1;
    }
    if (f.frag_index == 0) {
        dcx_reasm_reset(r);
        r->active = true;
        r->type = f.type;
        r->seq = f.seq;
        r->count = f.frag_count;
    } else if (!r->active || f.type != r->type || f.seq != r->seq || f.frag_count != r->count ||
               f.frag_index != r->next) {
        dcx_reasm_reset(r);
        return -DCX_ERR_BAD_FRAME;
    }
    if (r->len + f.payload_len > sizeof r->buf) {
        dcx_reasm_reset(r);
        return -DCX_ERR_REASSEMBLY_OVERFLOW;
    }
    memcpy(r->buf + r->len, f.payload, f.payload_len);
    r->len += f.payload_len;
    r->next = (uint8_t)(f.frag_index + 1);
    if (f.frag_index == f.frag_count - 1) {
        *out = (dcx_message_t){f.type, (uint8_t)(f.flags & ~(DCX_FLAG_FRAG | DCX_FLAG_LAST)), f.seq,
                               f.timestamp_ms, r->buf, r->len};
        r->active = false;
        return 1;
    }
    return 0;
}

int dcx_decode_hello(const uint8_t *p, size_t len, uint8_t *proto_ver, uint8_t nonce[DCX_NONCE_LEN])
{
    if (len != 1 + DCX_NONCE_LEN) return DCX_ERR_INVALID_PAYLOAD;
    *proto_ver = p[0];
    memcpy(nonce, p + 1, DCX_NONCE_LEN);
    return 0;
}

size_t dcx_encode_hello_ack(uint8_t proto_ver, uint32_t caps, const uint8_t gw_nonce[DCX_NONCE_LEN], uint8_t mode,
                            const char *firmware, uint8_t *out, size_t cap)
{
    size_t fw_len = strlen(firmware);
    if (fw_len > 255) fw_len = 255;
    size_t total = 23 + fw_len;
    if (cap < total) return 0;
    out[0] = proto_ver;
    dcx_put_u32(out + 1, caps);
    memcpy(out + 5, gw_nonce, DCX_NONCE_LEN);
    out[21] = mode;
    out[22] = (uint8_t)fw_len;
    memcpy(out + 23, firmware, fw_len);
    return total;
}

int dcx_decode_diag_request(const uint8_t *p, size_t len, dcx_diag_request_t *out)
{
    if (len < 13) return DCX_ERR_INVALID_PAYLOAD;
    out->corr = dcx_get_u16(p);
    out->bus = p[2];
    out->tx_id = dcx_get_u32(p + 3);
    out->rx_id = dcx_get_u32(p + 7);
    out->timeout_ms = dcx_get_u16(p + 11);
    out->request = p + 13;
    out->request_len = len - 13;
    return 0;
}

size_t dcx_encode_diag_response(uint16_t corr, uint8_t status, uint32_t rx_id, const uint8_t *resp, size_t resp_len,
                                uint8_t *out, size_t cap)
{
    if (cap < 7 + resp_len) return 0;
    dcx_put_u16(out, corr);
    out[2] = status;
    dcx_put_u32(out + 3, rx_id);
    if (resp_len) memcpy(out + 7, resp, resp_len);
    return 7 + resp_len;
}

size_t dcx_encode_can_record(const dcx_can_record_t *r, uint8_t *out)
{
    uint8_t dlc = r->dlc > 8 ? 8 : r->dlc;
    dcx_put_u32(out, r->ts_us);
    dcx_put_u32(out + 4, (r->can_id & 0x1FFFFFFFu) | (r->extended ? 0x80000000u : 0));
    out[8] = r->bus;
    out[9] = dlc;
    memcpy(out + 10, r->data, dlc);
    return 10u + dlc;
}

size_t dcx_encode_status(const dcx_status_t *s, uint8_t out[DCX_STATUS_LEN])
{
    dcx_put_u16(out, s->battery_mv);
    out[2] = s->mode;
    out[3] = s->bus_state;
    dcx_put_u32(out + 4, s->rx_frames);
    dcx_put_u32(out + 8, s->tx_frames);
    dcx_put_u16(out + 12, s->rx_errors);
    dcx_put_u16(out + 14, s->tx_errors);
    out[16] = s->buffer_pct;
    out[17] = (uint8_t)s->temp_c;
    dcx_put_u32(out + 18, s->uptime_s);
    dcx_put_u32(out + 22, s->log_records);
    return DCX_STATUS_LEN;
}

size_t dcx_encode_error(uint16_t code, const char *msg, uint8_t *out, size_t cap)
{
    size_t n = strlen(msg);
    if (cap < 2) return 0;
    if (n > cap - 2) n = cap - 2;
    dcx_put_u16(out, code);
    memcpy(out + 2, msg, n);
    return 2 + n;
}

int dcx_decode_control_request(const uint8_t *p, size_t len, dcx_control_request_t *out)
{
    if (len < 8) return DCX_ERR_INVALID_PAYLOAD;
    uint8_t n = p[7];
    if (n < 1 || n > DCX_CONTROL_ID_MAX || len != 8u + n) return DCX_ERR_INVALID_PAYLOAD;
    for (uint8_t i = 0; i < n; i++) {
        if (p[8 + i] < 0x21 || p[8 + i] > 0x7E) return DCX_ERR_INVALID_PAYLOAD;
    }
    out->corr = dcx_get_u16(p);
    out->confirm = dcx_get_u32(p + 2);
    out->confirmations = p[6];
    memcpy(out->control_id, p + 8, n);
    out->control_id[n] = '\0';
    return 0;
}

size_t dcx_encode_control_result(uint16_t corr, uint8_t status, int32_t readback, const char *msg, uint8_t *out,
                                 size_t cap)
{
    if (cap < 7) return 0;
    size_t n = msg ? strlen(msg) : 0;
    if (n > cap - 7) n = cap - 7;
    dcx_put_u16(out, corr);
    out[2] = status;
    dcx_put_u32(out + 3, (uint32_t)readback);
    if (n) memcpy(out + 7, msg, n);
    return 7 + n;
}

void dcx_auth_mac(const uint8_t *psk, size_t psk_len, const uint8_t cn[DCX_NONCE_LEN],
                  const uint8_t gn[DCX_NONCE_LEN], uint8_t mac[DCX_AUTH_MAC_LEN])
{
    uint8_t msg[4 + 2 * DCX_NONCE_LEN];
    memcpy(msg, "DCX1", 4);
    memcpy(msg + 4, cn, DCX_NONCE_LEN);
    memcpy(msg + 4 + DCX_NONCE_LEN, gn, DCX_NONCE_LEN);
    uint8_t full[32];
    dcx_hmac_sha256(psk, psk_len, msg, sizeof msg, full);
    memcpy(mac, full, DCX_AUTH_MAC_LEN);
    memset(full, 0, sizeof full);
}

bool dcx_ct_equal(const uint8_t *a, const uint8_t *b, size_t len)
{
    uint8_t diff = 0;
    for (size_t i = 0; i < len; i++) diff |= (uint8_t)(a[i] ^ b[i]);
    return diff == 0;
}

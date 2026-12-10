#include "dcx_gateway.h"

#include <string.h>

static uint32_t now(dcx_gateway_t *gw) { return gw->p.now_ms(gw->p.ctx); }

/* ---------------------------------------------------------------- output */

typedef struct {
    dcx_gateway_t *gw;
} sink_ctx_t;

static void sink(void *ctx, const uint8_t *raw, size_t len)
{
    dcx_gateway_t *gw = ((sink_ctx_t *)ctx)->gw;
    gw->p.send(gw->p.ctx, raw, len);
}

static void emit(dcx_gateway_t *gw, uint8_t type, const uint8_t *payload, size_t len)
{
    if (!gw->connected) return;
    gw->seq = (uint16_t)(gw->seq + 1);
    sink_ctx_t c = {gw};
    dcx_fragment(type, gw->seq, now(gw), payload, len, gw->max_payload, 0, sink, &c);
}

static void emit_error(dcx_gateway_t *gw, uint16_t code, const char *msg)
{
    uint8_t buf[96];
    size_t n = dcx_encode_error(code, msg, buf, sizeof buf);
    emit(gw, DCX_MSG_ERROR, buf, n);
}

static void emit_diag(dcx_gateway_t *gw, uint16_t corr, uint8_t status, uint32_t rx_id, const uint8_t *resp,
                      size_t len)
{
    static uint8_t buf[7 + DCX_ISOTP_MAX];
    size_t n = dcx_encode_diag_response(corr, status, rx_id, resp, len, buf, sizeof buf);
    emit(gw, DCX_MSG_DIAG_RESPONSE, buf, n);
}

static void emit_diag_text(dcx_gateway_t *gw, uint16_t corr, uint8_t status, const char *text)
{
    emit_diag(gw, corr, status, 0, (const uint8_t *)text, strlen(text));
}

/* ---------------------------------------------------------------- log ring */

static void log_append(dcx_log_t *log, const dcx_can_record_t *r)
{
    log->rec[log->total % DCX_LOG_CAPACITY] = *r;
    log->total++;
    if (log->count < DCX_LOG_CAPACITY) log->count++;
}

/* ---------------------------------------------------------------- ISO-TP glue */

static bool isotp_can_tx(void *ctx, uint32_t id, const uint8_t data[8])
{
    dcx_gateway_t *gw = ctx;
    /* Last line of defence: the CAN controller is only in normal (transmitting) mode in DIAG_READ. */
    if (!gw->authenticated || gw->mode != DCX_MODE_DIAG_READ) return false;
    if (!gw->p.can_tx(gw->p.ctx, gw->diag_bus, id, data)) return false;
    gw->tx_frames++;
    return true;
}

static void isotp_on_response(void *ctx, uint32_t rx_id, const uint8_t *p, size_t n)
{
    dcx_gateway_t *gw = ctx;
    uint8_t status = (n > 0 && p[0] == 0x7F) ? DCX_DIAG_NEGATIVE : DCX_DIAG_OK;
    emit_diag(gw, gw->diag_corr, status, rx_id, p, n);
}

/* ---------------------------------------------------------------- lifecycle */

void dcx_gw_init(dcx_gateway_t *gw, const dcx_gw_platform_t *p, const uint8_t *psk, dcx_target_t target,
                 const char *firmware, uint32_t caps)
{
    memset(gw, 0, sizeof *gw);
    gw->p = *p;
    if (psk) {
        memcpy(gw->psk, psk, 32);
        gw->psk_valid = true;
    }
    gw->target = target;
    gw->firmware = firmware;
    gw->caps = caps;
    gw->max_payload = dcx_max_payload_for_mtu(23);
    gw->mode = DCX_MODE_PASSIVE; /* log in listen-only mode from boot */
    dcx_isotp_io_t io = {isotp_can_tx, isotp_on_response, gw};
    dcx_isotp_init(&gw->isotp, &io);
    gw->p.apply_mode(gw->p.ctx, DCX_MODE_PASSIVE);
}

void dcx_gw_set_mtu(dcx_gateway_t *gw, uint16_t att_mtu)
{
    size_t mp = dcx_max_payload_for_mtu(att_mtu);
    if (mp > 0) gw->max_payload = mp;
}

void dcx_gw_on_connect(dcx_gateway_t *gw)
{
    gw->connected = true;
    gw->authenticated = false;
    gw->have_nonce = false;
    gw->max_payload = dcx_max_payload_for_mtu(23);
    gw->n_pending = 0;
    dcx_reasm_reset(&gw->reasm);
}

static void set_mode(dcx_gateway_t *gw, uint8_t mode)
{
    if (gw->mode == mode) return;
    if (gw->diag_active) {
        dcx_isotp_abort(&gw->isotp);
        gw->diag_active = false;
    }
    gw->mode = mode;
    gw->p.apply_mode(gw->p.ctx, (dcx_mode_t)mode);
}

void dcx_gw_on_disconnect(dcx_gateway_t *gw)
{
    gw->connected = false;
    gw->authenticated = false;
    gw->have_nonce = false;
    gw->n_pending = 0;
    /* Never stay in a transmitting mode without a client: fall back to listen-only logging. */
    if (gw->mode == DCX_MODE_DIAG_READ) set_mode(gw, DCX_MODE_PASSIVE);
}

/* ---------------------------------------------------------------- inbound */

static void handle_hello(dcx_gateway_t *gw, const dcx_message_t *m)
{
    uint8_t ver;
    if (dcx_decode_hello(m->payload, m->payload_len, &ver, gw->client_nonce)) {
        emit_error(gw, DCX_ERR_INVALID_PAYLOAD, "HELLO length");
        return;
    }
    gw->p.random(gw->p.ctx, gw->gw_nonce, DCX_NONCE_LEN);
    gw->have_nonce = true;
    gw->authenticated = false;
    uint8_t buf[23 + 255];
    size_t n = dcx_encode_hello_ack(DCX_VERSION, gw->caps, gw->gw_nonce, gw->mode, gw->firmware, buf, sizeof buf);
    emit(gw, DCX_MSG_HELLO_ACK, buf, n);
}

static void handle_auth(dcx_gateway_t *gw, const dcx_message_t *m)
{
    bool ok = false;
    uint32_t t = now(gw);
    bool locked = gw->auth_failures >= DCX_AUTH_MAX_FAILURES && (int32_t)(t - gw->auth_locked_until) < 0;
    if (!gw->psk_valid) {
        emit_error(gw, DCX_ERR_AUTH_FAILED, "no PSK provisioned");
    } else if (!locked && gw->have_nonce && m->payload_len == DCX_AUTH_MAC_LEN) {
        uint8_t expected[DCX_AUTH_MAC_LEN];
        dcx_auth_mac(gw->psk, sizeof gw->psk, gw->client_nonce, gw->gw_nonce, expected);
        ok = dcx_ct_equal(expected, m->payload, DCX_AUTH_MAC_LEN);
        memset(expected, 0, sizeof expected);
    }
    gw->have_nonce = false; /* one attempt per HELLO */
    gw->authenticated = ok;
    if (ok) {
        gw->auth_failures = 0;
    } else if (++gw->auth_failures >= DCX_AUTH_MAX_FAILURES) {
        gw->auth_locked_until = t + DCX_AUTH_LOCKOUT_MS;
    }
    uint8_t buf[5] = {ok ? 0 : 1};
    uint32_t session = 0;
    if (ok) gw->p.random(gw->p.ctx, (uint8_t *)&session, sizeof session);
    dcx_put_u32(buf + 1, session);
    emit(gw, DCX_MSG_AUTH_RESULT, buf, sizeof buf);
}

static void handle_mode_set(dcx_gateway_t *gw, const dcx_message_t *m)
{
    if (m->payload_len != 1 || m->payload[0] > DCX_MODE_DIAG_READ) {
        emit_error(gw, DCX_ERR_INVALID_PAYLOAD, "bad mode");
        return;
    }
    set_mode(gw, m->payload[0]);
    uint8_t st[2] = {gw->mode, 0};
    emit(gw, DCX_MSG_MODE_STATE, st, sizeof st);
}

static void handle_filter_set(dcx_gateway_t *gw, const dcx_message_t *m)
{
    uint8_t n = m->payload_len ? m->payload[0] : 0;
    if (m->payload_len != 1u + 8u * n || n > DCX_MAX_FILTERS) {
        emit_error(gw, DCX_ERR_INVALID_PAYLOAD, "bad filter list");
        return;
    }
    for (uint8_t i = 0; i < n; i++) {
        gw->filters[i].id = dcx_get_u32(m->payload + 1 + 8 * i);
        gw->filters[i].mask = dcx_get_u32(m->payload + 5 + 8 * i);
    }
    gw->n_filters = n;
    uint8_t ack[3];
    dcx_put_u16(ack, m->seq);
    ack[2] = 0;
    emit(gw, DCX_MSG_ACK, ack, sizeof ack);
}

static void handle_diag_request(dcx_gateway_t *gw, const dcx_message_t *m)
{
    dcx_diag_request_t req;
    if (dcx_decode_diag_request(m->payload, m->payload_len, &req)) {
        emit_error(gw, DCX_ERR_INVALID_PAYLOAD, "DIAG_REQUEST length");
        return;
    }
    if (gw->mode != DCX_MODE_DIAG_READ) {
        emit_diag(gw, req.corr, DCX_DIAG_WRONG_MODE, 0, NULL, 0);
        return;
    }
    dcx_decision_t d = dcx_policy_evaluate(gw->target, req.tx_id, req.request, req.request_len, NULL, 0);
    if (!d.allowed) {
        emit_diag_text(gw, req.corr, DCX_DIAG_POLICY_REJECTED, d.reason);
        return;
    }
    if (gw->target == DCX_TARGET_VEHICLE && req.bus != 0) {
        emit_diag_text(gw, req.corr, DCX_DIAG_POLICY_REJECTED, "diagnostics only on HS-CAN (bus 0)");
        return;
    }
    uint32_t t = now(gw);
    if (gw->target == DCX_TARGET_VEHICLE && (!gw->seen_can || t - gw->last_can_rx_ms > DCX_BUS_IDLE_MS)) {
        emit_diag_text(gw, req.corr, DCX_DIAG_BUS_ERROR, "bus idle: vehicle asleep, nothing sent");
        return;
    }
    if (gw->diag_active) {
        emit_diag_text(gw, req.corr, DCX_DIAG_BUS_ERROR, "busy");
        return;
    }
    uint16_t timeout = req.timeout_ms == 0 ? 1000 : req.timeout_ms;
    if (timeout < 50) timeout = 50;
    if (timeout > 5000) timeout = 5000;
    bool functional = req.tx_id == DCX_OBD_FUNCTIONAL_ID;
    uint32_t rx_lo = functional ? 0x7E8 : (req.rx_id ? req.rx_id : req.tx_id + 8);
    uint32_t rx_hi = functional ? 0x7EF : rx_lo;
    gw->diag_corr = req.corr;
    gw->diag_bus = req.bus;
    gw->diag_active = true;
    if (dcx_isotp_start(&gw->isotp, req.tx_id, rx_lo, rx_hi, req.request, req.request_len, timeout, t) != 0) {
        gw->diag_active = false;
        emit_diag_text(gw, req.corr, DCX_DIAG_BUS_ERROR, "transmit failed");
    }
}

static void handle_log_sync(dcx_gateway_t *gw, const dcx_message_t *m)
{
    if (m->payload_len != 4) {
        emit_error(gw, DCX_ERR_INVALID_PAYLOAD, "LOG_SYNC_REQUEST length");
        return;
    }
    uint32_t from = dcx_get_u32(m->payload);
    uint32_t oldest = gw->log.total - gw->log.count;
    if (from < oldest) from = oldest;
    size_t per_chunk = (gw->max_payload - 5) / DCX_CAN_RECORD_MAX;
    if (per_chunk == 0) per_chunk = 1;
    if (per_chunk > 255) per_chunk = 255;
    static uint8_t buf[5 + 255 * DCX_CAN_RECORD_MAX];
    while (from < gw->log.total) {
        size_t n = 0, off = 5;
        uint32_t start = from;
        while (n < per_chunk && from < gw->log.total) {
            off += dcx_encode_can_record(&gw->log.rec[from % DCX_LOG_CAPACITY], buf + off);
            n++;
            from++;
        }
        dcx_put_u32(buf, start);
        buf[4] = (uint8_t)n;
        emit(gw, DCX_MSG_LOG_CHUNK, buf, off);
    }
    uint8_t done[4];
    dcx_put_u32(done, gw->log.total);
    emit(gw, DCX_MSG_LOG_SYNC_DONE, done, sizeof done);
}

static void handle(dcx_gateway_t *gw, const dcx_message_t *m)
{
    switch (m->type) {
    case DCX_MSG_HELLO:
        handle_hello(gw, m);
        return;
    case DCX_MSG_AUTH:
        handle_auth(gw, m);
        return;
    default:
        break;
    }
    if (!gw->authenticated) {
        emit_error(gw, DCX_ERR_NOT_AUTHENTICATED, "authenticate first");
        return;
    }
    switch (m->type) {
    case DCX_MSG_MODE_SET:
        handle_mode_set(gw, m);
        break;
    case DCX_MSG_FILTER_SET:
        handle_filter_set(gw, m);
        break;
    case DCX_MSG_DIAG_REQUEST:
        handle_diag_request(gw, m);
        break;
    case DCX_MSG_LOG_SYNC_REQUEST:
        handle_log_sync(gw, m);
        break;
    case DCX_MSG_ACK:
    case DCX_MSG_ERROR:
        break;
    default:
        emit_error(gw, DCX_ERR_UNSUPPORTED_TYPE, "unsupported message type");
        break;
    }
}

void dcx_gw_receive(dcx_gateway_t *gw, const uint8_t *raw, size_t len)
{
    dcx_message_t m;
    int r = dcx_reasm_feed(&gw->reasm, raw, len, &m);
    if (r < 0) {
        emit_error(gw, (uint16_t)(-r), r == -DCX_ERR_REASSEMBLY_OVERFLOW ? "message too large" : "bad frame");
        return;
    }
    if (r == 1) handle(gw, &m);
}

/* ---------------------------------------------------------------- CAN input */

static bool match_filters(const dcx_gateway_t *gw, uint32_t id)
{
    if (gw->n_filters == 0) return true;
    for (uint8_t i = 0; i < gw->n_filters; i++) {
        if ((id & gw->filters[i].mask) == (gw->filters[i].id & gw->filters[i].mask)) return true;
    }
    return false;
}

void dcx_gw_on_can(dcx_gateway_t *gw, const dcx_can_record_t *rec)
{
    gw->rx_frames++;
    gw->last_can_rx_ms = now(gw);
    gw->seen_can = true;
    if (gw->diag_active && rec->bus == gw->diag_bus && !rec->extended) {
        dcx_isotp_on_frame(&gw->isotp, rec->can_id, rec->data, rec->dlc, gw->last_can_rx_ms);
    }
    if (gw->mode != DCX_MODE_PASSIVE || !match_filters(gw, rec->can_id)) return;
    log_append(&gw->log, rec);
    if (!gw->authenticated) return;
    if (gw->n_pending == DCX_PENDING_MAX) {
        gw->dropped++;
        return;
    }
    if (gw->n_pending == 0) gw->pending_since = gw->last_can_rx_ms;
    gw->pending[gw->n_pending++] = *rec;
}

/* ---------------------------------------------------------------- periodic */

static void flush_pending(dcx_gateway_t *gw)
{
    size_t per_msg = (gw->max_payload - 1) / DCX_CAN_RECORD_MAX;
    if (per_msg == 0) per_msg = 1;
    uint8_t buf[1 + DCX_PENDING_MAX * DCX_CAN_RECORD_MAX];
    size_t i = 0;
    while (i < gw->n_pending) {
        size_t n = 0, off = 1;
        while (n < per_msg && i < gw->n_pending) {
            off += dcx_encode_can_record(&gw->pending[i], buf + off);
            n++;
            i++;
        }
        buf[0] = (uint8_t)n;
        emit(gw, DCX_MSG_CAN_FRAMES, buf, off);
    }
    gw->n_pending = 0;
}

void dcx_gw_poll(dcx_gateway_t *gw)
{
    uint32_t t = now(gw);
    if (gw->diag_active) {
        if (dcx_isotp_poll(&gw->isotp, t) == DCX_ISOTP_DONE) {
            gw->diag_active = false;
            if (gw->isotp.error != DCX_ISOTP_OK) {
                emit_diag_text(gw, gw->diag_corr, DCX_DIAG_BUS_ERROR, "ISO-TP error");
            } else if (gw->isotp.responses == 0) {
                emit_diag(gw, gw->diag_corr, DCX_DIAG_TIMEOUT, 0, NULL, 0);
            }
            gw->isotp.state = DCX_ISOTP_IDLE;
        }
    }
    if (gw->n_pending > 0) {
        size_t per_msg = (gw->max_payload - 1) / DCX_CAN_RECORD_MAX;
        if (gw->n_pending >= per_msg || t - gw->pending_since >= DCX_FLUSH_PERIOD_MS) flush_pending(gw);
    }
    if (gw->authenticated && t - gw->last_status_ms >= DCX_STATUS_PERIOD_MS) {
        gw->last_status_ms = t;
        dcx_status_t s = {0};
        gw->p.fill_status(gw->p.ctx, &s);
        s.mode = gw->mode;
        s.rx_frames = gw->rx_frames;
        s.tx_frames = gw->tx_frames;
        s.buffer_pct = (uint8_t)(gw->log.count * 100u / DCX_LOG_CAPACITY);
        s.uptime_s = t / 1000;
        s.log_records = gw->log.total;
        uint8_t buf[DCX_STATUS_LEN];
        dcx_encode_status(&s, buf);
        emit(gw, DCX_MSG_STATUS, buf, sizeof buf);
    }
}

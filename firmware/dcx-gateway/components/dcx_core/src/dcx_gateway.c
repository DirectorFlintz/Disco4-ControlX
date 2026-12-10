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

static void emit_control(dcx_gateway_t *gw, uint16_t corr, uint8_t status, int32_t readback, const char *msg)
{
    uint8_t buf[7 + 2 * DCX_CONTROL_TEXT_LEN];
    size_t n = dcx_encode_control_result(corr, status, readback, msg, buf, sizeof buf);
    emit(gw, DCX_MSG_CONTROL_RESULT, buf, n);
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
    if (!gw->p.can_tx(gw->p.ctx, gw->diag_bus, id, data, 8)) return false;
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
    gw->last_confirm = 0;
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
    if (gw->ctl_active) {
        gw->ctl_active = false;
        emit_control(gw, gw->ctl_corr, DCX_CONTROL_WRONG_MODE, DCX_READBACK_UNKNOWN, "avbrutt: modus endret");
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
    gw->last_confirm = 0;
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

/* ---------------------------------------------------------------- policy v2 control */

static bool bus_awake(dcx_gateway_t *gw, uint32_t t)
{
    return gw->seen_can && t - gw->last_can_rx_ms <= DCX_BUS_IDLE_MS;
}

/* Only measurements newer than DCX_SIGNAL_MAX_AGE_MS count. */
static void fresh_signals(const dcx_gateway_t *gw, uint32_t t, dcx_signal_state_t *st)
{
    for (size_t i = 0; i < DCX_SIGNAL_COUNT; i++) {
        st->v[i] = gw->sig[i];
        if (st->v[i].present && t - gw->sig_at_ms[i] > DCX_SIGNAL_MAX_AGE_MS) st->v[i].present = false;
    }
}

static int32_t readback_value(const dcx_gateway_t *gw, size_t index, uint32_t t)
{
    int8_t s = DCX_CONTROLS[index].readback;
    if (s < 0 || (size_t)s >= DCX_SIGNAL_COUNT) return DCX_READBACK_UNKNOWN;
    dcx_signal_state_t st;
    fresh_signals(gw, t, &st);
    const dcx_signal_value_t *v = &st.v[s];
    if (!v->present || !dcx_signal_trusted(gw->target, v->verification)) return DCX_READBACK_UNKNOWN;
    double x = v->value * 1000.0;
    if (x >= 2147483647.0) return INT32_MAX;
    if (x <= -2147483647.0) return -INT32_MAX;
    return (int32_t)(x < 0 ? x - 0.5 : x + 0.5);
}

/* Last line of defence for control frames: authenticated, DIAG_READ (HS-CAN in normal mode), HS-CAN only,
 * 11-bit outside the diagnostic range. */
static bool control_can_tx(dcx_gateway_t *gw, const dcx_control_frame_t *f)
{
    if (!gw->authenticated || gw->mode != DCX_MODE_DIAG_READ || f->bus != DCX_CAN_HS) return false;
    if (f->can_id >= 0x700u || f->len > 8) return false;
    uint8_t data[8] = {0};
    memcpy(data, f->data, f->len);
    if (!gw->p.can_tx(gw->p.ctx, 0, f->can_id, data, f->len)) return false;
    gw->tx_frames++;
    return true;
}

static void control_pump(dcx_gateway_t *gw, uint32_t t)
{
    if (!gw->ctl_active || (int32_t)(t - gw->ctl_next_ms) < 0) return;
    if (!control_can_tx(gw, gw->ctl_frame)) {
        gw->ctl_active = false;
        emit_control(gw, gw->ctl_corr, DCX_CONTROL_BUS_ERROR, DCX_READBACK_UNKNOWN, "sending feilet");
        return;
    }
    if (--gw->ctl_left == 0) {
        gw->ctl_active = false;
        emit_control(gw, gw->ctl_corr, DCX_CONTROL_SENT, readback_value(gw, gw->ctl_index, t), "sendt");
        return;
    }
    gw->ctl_next_ms = t + gw->ctl_frame->interval_ms;
}

static void handle_control_request(dcx_gateway_t *gw, const dcx_message_t *m)
{
    dcx_control_request_t req;
    if (dcx_decode_control_request(m->payload, m->payload_len, &req)) {
        emit_error(gw, DCX_ERR_INVALID_PAYLOAD, "CONTROL_REQUEST length");
        return;
    }
    if (gw->mode != DCX_MODE_DIAG_READ) {
        emit_control(gw, req.corr, DCX_CONTROL_WRONG_MODE, DCX_READBACK_UNKNOWN, "gatewayen er ikke i DIAG_READ");
        return;
    }
    if (gw->ctl_active || gw->diag_active) {
        emit_control(gw, req.corr, DCX_CONTROL_BUS_ERROR, DCX_READBACK_UNKNOWN, "opptatt");
        return;
    }
    bool confirmed = req.confirm > gw->last_confirm;
    if (confirmed) gw->last_confirm = req.confirm; /* each confirmation counts once */
    uint32_t t = now(gw);
    dcx_signal_state_t st;
    fresh_signals(gw, t, &st);
    static dcx_control_decision_t d; /* ~560 bytes: keep off the task stack */
    dcx_control_evaluate(req.control_id, gw->target, &st, confirmed, req.confirmations, t, gw->ctl_last, &d);
    if (!d.allowed) {
        char msg[2 * DCX_CONTROL_TEXT_LEN];
        dcx_control_message(&d, msg, sizeof msg);
        emit_control(gw, req.corr, d.n_failed ? DCX_CONTROL_PRECONDITION_FAILED : DCX_CONTROL_POLICY_REJECTED,
                     DCX_READBACK_UNKNOWN, msg);
        return;
    }
    size_t index = 0;
    const dcx_control_frame_t *f = dcx_control_frame_for(dcx_control_find(req.control_id, &index), gw->target);
    if (!f || f->bus != DCX_CAN_HS) {
        emit_control(gw, req.corr, DCX_CONTROL_POLICY_REJECTED, DCX_READBACK_UNKNOWN,
                     "styring på MS-CAN støttes ikke: MS-CAN er bare lytting i fastvaren");
        return;
    }
    if (gw->target != DCX_TARGET_SIMULATOR && !bus_awake(gw, t)) {
        emit_control(gw, req.corr, DCX_CONTROL_BUS_ERROR, DCX_READBACK_UNKNOWN,
                     "bussen er stille (bilen sover), ingenting sendt");
        return;
    }
    gw->ctl_last[index].sent = true;
    gw->ctl_last[index].at_ms = t;
    gw->ctl_active = true;
    gw->ctl_corr = req.corr;
    gw->ctl_index = index;
    gw->ctl_frame = f;
    gw->ctl_left = f->repeat;
    gw->ctl_next_ms = t;
    control_pump(gw, t);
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
    case DCX_MSG_CONTROL_REQUEST:
        handle_control_request(gw, m);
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
    if (!rec->extended) {
        for (size_t i = 0; i < DCX_SIGNAL_COUNT; i++) {
            const dcx_signal_layout_t *l = dcx_signal_layout_for(i, gw->target);
            double v;
            if (!l || l->bus != rec->bus || l->can_id != rec->can_id) continue;
            if (!dcx_signal_decode(l, rec->data, rec->dlc, &v)) continue;
            gw->sig[i].present = true;
            gw->sig[i].value = v;
            gw->sig[i].verification = gw->target == DCX_TARGET_SIMULATOR ? DCX_VER_SIMULATED
                                                                         : DCX_SIGNALS[i].vehicle_verification;
            gw->sig_at_ms[i] = gw->last_can_rx_ms;
        }
    }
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
    control_pump(gw, t);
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

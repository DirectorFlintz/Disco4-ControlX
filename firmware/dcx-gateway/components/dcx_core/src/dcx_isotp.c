#include "dcx_isotp.h"

#include <string.h>

static bool time_reached(uint32_t now, uint32_t t) { return (int32_t)(now - t) >= 0; }

static bool send_padded(dcx_isotp_t *t, uint32_t id, const uint8_t *bytes, size_t n)
{
    uint8_t f[8];
    memset(f, DCX_ISOTP_PAD, sizeof f);
    memcpy(f, bytes, n);
    return t->io.can_tx(t->io.ctx, id, f);
}

void dcx_isotp_init(dcx_isotp_t *t, const dcx_isotp_io_t *io)
{
    memset(t, 0, sizeof *t);
    t->io = *io;
}

void dcx_isotp_abort(dcx_isotp_t *t)
{
    t->state = DCX_ISOTP_IDLE;
    t->wait_fc = false;
    for (int i = 0; i < DCX_ISOTP_SLOTS; i++) {
        t->slots[i].active = false;
        t->slots[i].done = false;
    }
}

static void fail(dcx_isotp_t *t, dcx_isotp_error_t e)
{
    t->error = e;
    t->state = DCX_ISOTP_DONE;
}

int dcx_isotp_start(dcx_isotp_t *t, uint32_t tx_id, uint32_t rx_lo, uint32_t rx_hi, const uint8_t *req, size_t len,
                    uint16_t timeout_ms, uint32_t now_ms)
{
    if (len == 0 || len > DCX_ISOTP_REQ_MAX || rx_hi < rx_lo) return DCX_ISOTP_ERR_TX;
    bool functional = rx_hi != rx_lo;
    if (functional && (len > 7 || rx_hi - rx_lo >= DCX_ISOTP_SLOTS)) return DCX_ISOTP_ERR_TX;
    dcx_isotp_abort(t);
    t->error = DCX_ISOTP_OK;
    t->tx_id = tx_id;
    t->rx_lo = rx_lo;
    t->rx_hi = rx_hi;
    t->functional = functional;
    memcpy(t->req, req, len);
    t->req_len = len;
    t->responses = 0;
    t->deadline = now_ms + timeout_ms;
    t->state = DCX_ISOTP_BUSY;
    if (len <= 7) {
        uint8_t sf[8];
        sf[0] = (uint8_t)len;
        memcpy(sf + 1, req, len);
        if (!send_padded(t, tx_id, sf, len + 1)) {
            fail(t, DCX_ISOTP_ERR_TX);
            return DCX_ISOTP_ERR_TX;
        }
        return 0;
    }
    uint8_t ff[8] = {(uint8_t)(0x10 | (len >> 8)), (uint8_t)len};
    memcpy(ff + 2, req, 6);
    if (!t->io.can_tx(t->io.ctx, tx_id, ff)) {
        fail(t, DCX_ISOTP_ERR_TX);
        return DCX_ISOTP_ERR_TX;
    }
    t->tx_off = 6;
    t->tx_sn = 1;
    t->wait_fc = true;
    t->fc_deadline = now_ms + DCX_ISOTP_N_BS_MS;
    return 0;
}

static uint8_t decode_stmin(uint8_t v)
{
    if (v <= 0x7F) return v;
    if (v >= 0xF1 && v <= 0xF9) return 1; /* 100-900 us, round up to 1 ms */
    return 0x7F;                          /* reserved: use the maximum */
}

static void handle_fc(dcx_isotp_t *t, const uint8_t *d, uint32_t now)
{
    uint8_t fs = d[0] & 0x0F;
    if (fs == 1) { /* wait */
        t->fc_deadline = now + DCX_ISOTP_N_BS_MS;
        return;
    }
    if (fs != 0) {
        fail(t, DCX_ISOTP_ERR_FC);
        return;
    }
    t->wait_fc = false;
    t->bs_unlimited = d[1] == 0;
    t->bs_left = d[1];
    t->stmin_ms = decode_stmin(d[2]);
    t->next_cf_ms = now;
}

static void complete_slot(dcx_isotp_t *t, dcx_isotp_slot_t *s, const uint8_t *p, size_t n, uint32_t now)
{
    s->active = false;
    /* 7F xx 78 = response pending: keep waiting for the real answer. */
    if (n >= 3 && p[0] == 0x7F && p[2] == 0x78) {
        t->deadline = now + DCX_ISOTP_P2STAR_MS;
        return;
    }
    s->done = true;
    t->responses++;
    t->io.on_response(t->io.ctx, s->rx_id, p, n);
    if (!t->functional) t->state = DCX_ISOTP_DONE;
}

void dcx_isotp_on_frame(dcx_isotp_t *t, uint32_t id, const uint8_t *d, uint8_t dlc, uint32_t now)
{
    if (t->state != DCX_ISOTP_BUSY || id < t->rx_lo || id > t->rx_hi || dlc < 1) return;
    dcx_isotp_slot_t *s = &t->slots[t->functional ? id - t->rx_lo : 0];
    if (s->done && t->functional) return;
    s->rx_id = id;
    uint8_t pci = d[0] >> 4;
    switch (pci) {
    case 0x0: { /* single frame */
        uint8_t n = d[0] & 0x0F;
        if (n == 0 || n > 7 || n > dlc - 1) return;
        complete_slot(t, s, d + 1, n, now);
        break;
    }
    case 0x1: { /* first frame: answer with flow control (CTS, BS 0, STmin 0) */
        if (dlc < 8) return;
        size_t n = ((size_t)(d[0] & 0x0F) << 8) | d[1];
        if (n < 8) return;
        s->expected = n > DCX_ISOTP_MAX ? DCX_ISOTP_MAX : n;
        memcpy(s->buf, d + 2, 6);
        s->len = 6;
        s->next_sn = 1;
        s->active = true;
        uint32_t fc_id = t->functional ? id - 8 : t->tx_id;
        const uint8_t fc[3] = {0x30, 0x00, 0x00};
        if (!send_padded(t, fc_id, fc, sizeof fc)) fail(t, DCX_ISOTP_ERR_TX);
        break;
    }
    case 0x2: { /* consecutive frame */
        if (!s->active) return;
        if ((d[0] & 0x0F) != s->next_sn) {
            s->active = false;
            if (!t->functional) fail(t, DCX_ISOTP_ERR_SEQUENCE);
            return;
        }
        s->next_sn = (uint8_t)((s->next_sn + 1) & 0x0F);
        size_t remaining = s->expected - s->len;
        size_t take = remaining < 7 ? remaining : 7;
        if (take > (size_t)(dlc - 1)) take = (size_t)(dlc - 1);
        memcpy(s->buf + s->len, d + 1, take);
        s->len += take;
        if (s->len >= s->expected) complete_slot(t, s, s->buf, s->expected, now);
        break;
    }
    case 0x3: /* flow control for our multi-frame request */
        if (t->wait_fc && !t->functional && dlc >= 3) handle_fc(t, d, now);
        break;
    default:
        break;
    }
}

dcx_isotp_state_t dcx_isotp_poll(dcx_isotp_t *t, uint32_t now)
{
    if (t->state != DCX_ISOTP_BUSY) return t->state;
    if (t->wait_fc) {
        if (time_reached(now, t->fc_deadline)) fail(t, DCX_ISOTP_ERR_FC);
        return t->state;
    }
    while (t->tx_off < t->req_len && time_reached(now, t->next_cf_ms)) {
        uint8_t cf[8];
        size_t take = t->req_len - t->tx_off < 7 ? t->req_len - t->tx_off : 7;
        cf[0] = (uint8_t)(0x20 | t->tx_sn);
        memcpy(cf + 1, t->req + t->tx_off, take);
        if (!send_padded(t, t->tx_id, cf, take + 1)) {
            fail(t, DCX_ISOTP_ERR_TX);
            return t->state;
        }
        t->tx_off += take;
        t->tx_sn = (uint8_t)((t->tx_sn + 1) & 0x0F);
        t->next_cf_ms = now + t->stmin_ms;
        if (!t->bs_unlimited && t->tx_off < t->req_len && --t->bs_left == 0) {
            t->wait_fc = true;
            t->fc_deadline = now + DCX_ISOTP_N_BS_MS;
            break;
        }
        if (t->stmin_ms > 0) break;
    }
    if (time_reached(now, t->deadline)) t->state = DCX_ISOTP_DONE;
    return t->state;
}

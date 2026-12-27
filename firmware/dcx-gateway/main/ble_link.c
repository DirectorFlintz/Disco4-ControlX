/*
 * NimBLE GATT server for DCX Link v1.
 *   Service 9887E060-8F48-4228-95C5-E74684DE011B
 *   RX 8FB3CFBC-... (phone -> gateway): write, encrypted link required
 *   TX 8B5E6020-... (gateway -> phone): notify
 * Pairing: LE Secure Connections, bonding, Just Works (no display). Authentication of the phone
 * happens one layer up with the HMAC-SHA256 PSK handshake (spec/dcx-link-v1.md).
 * Not compiled in this repository's CI: verify against ESP-IDF v6.1 on hardware.
 */
#include "ble_link.h"

#include <string.h>

#include "dcx_link.h"
#include "esp_log.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "host/ble_hs.h"
#include "host/util/util.h"
#include "nimble/nimble_port.h"
#include "nimble/nimble_port_freertos.h"
#include "services/gap/ble_svc_gap.h"
#include "services/gatt/ble_svc_gatt.h"

void ble_store_config_init(void);

static const char *TAG = "ble";

/* UUIDs in little-endian byte order. */
static const ble_uuid128_t SVC_UUID = BLE_UUID128_INIT(0x1b, 0x01, 0xde, 0x84, 0x46, 0xe7, 0xc5, 0x95, 0x28, 0x42,
                                                       0x48, 0x8f, 0x60, 0xe0, 0x87, 0x98);
static const ble_uuid128_t RX_UUID = BLE_UUID128_INIT(0x2c, 0x7d, 0x86, 0x5b, 0xce, 0xec, 0xd5, 0x96, 0xa0, 0x4e,
                                                      0xbb, 0xf1, 0xbc, 0xcf, 0xb3, 0x8f);
static const ble_uuid128_t TX_UUID = BLE_UUID128_INIT(0x91, 0xca, 0x66, 0x1b, 0xf5, 0x55, 0x06, 0x8c, 0x5e, 0x4a,
                                                      0x7a, 0xda, 0x20, 0x60, 0x5e, 0x8b);

static uint16_t s_tx_handle;
static volatile uint16_t s_conn = BLE_HS_CONN_HANDLE_NONE;
static volatile bool s_subscribed;
static uint8_t s_own_addr_type;
static bool s_slow_adv;
static char s_name[24];
static ble_link_rx_cb_t s_rx_cb;
static ble_link_event_cb_t s_ev_cb;

static int chr_access(uint16_t conn_handle, uint16_t attr_handle, struct ble_gatt_access_ctxt *ctxt, void *arg)
{
    (void)conn_handle;
    (void)attr_handle;
    (void)arg;
    if (ctxt->op != BLE_GATT_ACCESS_OP_WRITE_CHR) return BLE_ATT_ERR_UNLIKELY;
    uint8_t buf[DCX_OVERHEAD + DCX_MAX_FRAME_PAYLOAD];
    if (OS_MBUF_PKTLEN(ctxt->om) > sizeof buf) return BLE_ATT_ERR_INVALID_ATTR_VALUE_LEN;
    uint16_t len = 0;
    if (ble_hs_mbuf_to_flat(ctxt->om, buf, sizeof buf, &len) != 0) return BLE_ATT_ERR_UNLIKELY;
    s_rx_cb(buf, len);
    return 0;
}

static const struct ble_gatt_svc_def s_services[] = {
    {
        .type = BLE_GATT_SVC_TYPE_PRIMARY,
        .uuid = &SVC_UUID.u,
        .characteristics =
            (struct ble_gatt_chr_def[]){
                {
                    .uuid = &RX_UUID.u,
                    .access_cb = chr_access,
                    .flags = BLE_GATT_CHR_F_WRITE | BLE_GATT_CHR_F_WRITE_NO_RSP | BLE_GATT_CHR_F_WRITE_ENC,
                },
                {
                    .uuid = &TX_UUID.u,
                    .access_cb = chr_access,
                    .val_handle = &s_tx_handle,
                    .flags = BLE_GATT_CHR_F_NOTIFY,
                },
                {0},
            },
    },
    {0},
};

static int gap_event(struct ble_gap_event *event, void *arg);

static void advertise(void)
{
    struct ble_hs_adv_fields fields = {0};
    fields.flags = BLE_HS_ADV_F_DISC_GEN | BLE_HS_ADV_F_BREDR_UNSUP;
    fields.uuids128 = (ble_uuid128_t *)&SVC_UUID;
    fields.num_uuids128 = 1;
    fields.uuids128_is_complete = 1;
    int rc = ble_gap_adv_set_fields(&fields);
    if (rc != 0) {
        ESP_LOGE(TAG, "adv fields: %d", rc);
        return;
    }
    struct ble_hs_adv_fields rsp = {0};
    rsp.name = (uint8_t *)s_name;
    rsp.name_len = (uint8_t)strlen(s_name);
    rsp.name_is_complete = 1;
    ble_gap_adv_rsp_set_fields(&rsp);

    struct ble_gap_adv_params params = {0};
    params.conn_mode = BLE_GAP_CONN_MODE_UND;
    params.disc_mode = BLE_GAP_DISC_MODE_GEN;
    /* Units of 0.625 ms: 244 = 152.5 ms, 1636 = 1022.5 ms (Accessory Design Guidelines). */
    params.itvl_min = s_slow_adv ? 1636 : 244;
    params.itvl_max = s_slow_adv ? 1636 : 244;
    rc = ble_gap_adv_start(s_own_addr_type, NULL, BLE_HS_FOREVER, &params, gap_event, NULL);
    if (rc != 0 && rc != BLE_HS_EALREADY) ESP_LOGE(TAG, "adv start: %d", rc);
}

static void request_connection_parameters(uint16_t conn)
{
    /* 15-30 ms interval, no latency, 6 s supervision timeout. */
    struct ble_gap_upd_params p = {
        .itvl_min = 12, .itvl_max = 24, .latency = 0, .supervision_timeout = 600, .min_ce_len = 0, .max_ce_len = 0,
    };
    int rc = ble_gap_update_params(conn, &p);
    if (rc != 0) ESP_LOGW(TAG, "conn params: %d", rc);
}

/*
 * Pair, or re-encrypt with the bond, right away. A bonded phone often encrypts the link by itself before NimBLE
 * reports the connection (NimBLE holds back the encryption event until then). It ignores a security request on
 * a link that is already encrypted, and the request would then time out after 30 s.
 */
static void start_encryption(uint16_t conn)
{
    struct ble_gap_conn_desc desc;
    bool encrypted = ble_gap_conn_find(conn, &desc) == 0 && desc.sec_state.encrypted;
    ESP_LOGI(TAG, "connected, link %s", encrypted ? "already encrypted" : "not encrypted yet");
    if (encrypted) return;
    int rc = ble_gap_security_initiate(conn);
    if (rc != 0 && rc != BLE_HS_EALREADY) ESP_LOGW(TAG, "security request: %d", rc);
}

static int gap_event(struct ble_gap_event *event, void *arg)
{
    (void)arg;
    switch (event->type) {
    case BLE_GAP_EVENT_CONNECT:
        if (event->connect.status == 0) {
            s_conn = event->connect.conn_handle;
            s_subscribed = false;
            request_connection_parameters(s_conn);
            start_encryption(s_conn);
            s_ev_cb(BLE_LINK_CONNECTED, 23);
        } else {
            advertise();
        }
        break;
    case BLE_GAP_EVENT_DISCONNECT:
        s_conn = BLE_HS_CONN_HANDLE_NONE;
        s_subscribed = false;
        s_ev_cb(BLE_LINK_DISCONNECTED, 0);
        advertise();
        break;
    case BLE_GAP_EVENT_MTU:
        s_ev_cb(BLE_LINK_MTU, event->mtu.value);
        break;
    case BLE_GAP_EVENT_SUBSCRIBE:
        if (event->subscribe.attr_handle == s_tx_handle) s_subscribed = event->subscribe.cur_notify;
        break;
    case BLE_GAP_EVENT_ENC_CHANGE:
        ESP_LOGI(TAG, "encryption change: %d", event->enc_change.status);
        break;
    case BLE_GAP_EVENT_REPEAT_PAIRING: {
        /* The phone lost its bond: forget ours and pair again. */
        struct ble_gap_conn_desc desc;
        if (ble_gap_conn_find(event->repeat_pairing.conn_handle, &desc) == 0) {
            ble_store_util_delete_peer(&desc.peer_id_addr);
        }
        return BLE_GAP_REPEAT_PAIRING_RETRY;
    }
    case BLE_GAP_EVENT_ADV_COMPLETE:
        advertise();
        break;
    default:
        break;
    }
    return 0;
}

static void on_sync(void)
{
    ble_hs_util_ensure_addr(0);
    ble_hs_id_infer_auto(0, &s_own_addr_type);
    advertise();
}

static void on_reset(int reason) { ESP_LOGW(TAG, "host reset: %d", reason); }

static void host_task(void *param)
{
    (void)param;
    nimble_port_run();
    nimble_port_freertos_deinit();
}

esp_err_t ble_link_init(const char *name, ble_link_rx_cb_t rx_cb, ble_link_event_cb_t ev_cb)
{
    s_rx_cb = rx_cb;
    s_ev_cb = ev_cb;
    strncpy(s_name, name, sizeof s_name - 1);
    esp_err_t err = nimble_port_init();
    if (err != ESP_OK) return err;

    ble_hs_cfg.sync_cb = on_sync;
    ble_hs_cfg.reset_cb = on_reset;
    ble_hs_cfg.store_status_cb = ble_store_util_status_rr;
    ble_hs_cfg.sm_io_cap = BLE_SM_IO_CAP_NO_IO;
    ble_hs_cfg.sm_bonding = 1;
    ble_hs_cfg.sm_mitm = 0;
    ble_hs_cfg.sm_sc = 1;
    ble_hs_cfg.sm_our_key_dist = BLE_SM_PAIR_KEY_DIST_ENC | BLE_SM_PAIR_KEY_DIST_ID;
    ble_hs_cfg.sm_their_key_dist = BLE_SM_PAIR_KEY_DIST_ENC | BLE_SM_PAIR_KEY_DIST_ID;

    ble_svc_gap_init();
    ble_svc_gatt_init();
    int rc = ble_gatts_count_cfg(s_services);
    if (rc == 0) rc = ble_gatts_add_svcs(s_services);
    if (rc != 0) return ESP_FAIL;
    ble_svc_gap_device_name_set(s_name);
    ble_store_config_init();
    nimble_port_freertos_init(host_task);
    return ESP_OK;
}

bool ble_link_send(const uint8_t *raw, size_t len)
{
    for (int attempt = 0; attempt < 50; attempt++) {
        uint16_t conn = s_conn;
        if (conn == BLE_HS_CONN_HANDLE_NONE || !s_subscribed) return false;
        struct os_mbuf *om = ble_hs_mbuf_from_flat(raw, (uint16_t)len);
        if (om) {
            int rc = ble_gatts_notify_custom(conn, s_tx_handle, om); /* consumes om */
            if (rc == 0) return true;
            if (rc != BLE_HS_ENOMEM && rc != BLE_HS_EBUSY) return false;
        }
        vTaskDelay(pdMS_TO_TICKS(2));
    }
    return false;
}

void ble_link_set_slow_advertising(bool slow)
{
    if (slow == s_slow_adv) return;
    s_slow_adv = slow;
    if (s_conn == BLE_HS_CONN_HANDLE_NONE) {
        ble_gap_adv_stop();
        advertise();
    }
}

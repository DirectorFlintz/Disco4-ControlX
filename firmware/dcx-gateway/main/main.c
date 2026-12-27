/*
 * DCX CAN gateway for ESP32-C6.
 *
 * One gateway task owns all protocol state (components/dcx_core). The NimBLE host task and the TWAI ISR
 * only copy data into queues. The CAN controllers start in listen-only mode and only switch HS-CAN to
 * normal mode when an authenticated client selects DIAG_READ. Every request passes the vehicle policy.
 */
#include <stdio.h>
#include <string.h>

#include "ble_link.h"
#include "can_bus.h"
#include "dcx_gateway.h"
#include "driver/gpio.h"
#include "esp_log.h"
#include "esp_mac.h"
#include "esp_random.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/queue.h"
#include "freertos/task.h"
#include "keys.h"
#include "nvs_flash.h"
#include "power.h"
#include "sdkconfig.h"

static const char *TAG = "dcx";
#define FIRMWARE_VERSION "dcx-gw 0.1.0"

typedef enum { EV_BLE_RX, EV_CONNECTED, EV_DISCONNECTED, EV_MTU } gw_event_type_t;

typedef struct {
    gw_event_type_t type;
    uint16_t value;
    uint16_t len;
    uint8_t data[DCX_OVERHEAD + DCX_MAX_FRAME_PAYLOAD];
} gw_event_t;

static QueueHandle_t s_can_queue;
static QueueHandle_t s_event_queue;
static dcx_gateway_t s_gw; /* large (log ring + ISO-TP buffers): keep it static */

/* Lab key (bytes 0..31). Public: only for emulator and bench builds. */
static const uint8_t LAB_PSK[32] = {0,  1,  2,  3,  4,  5,  6,  7,  8,  9,  10, 11, 12, 13, 14, 15,
                                    16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31};

/* ---------------------------------------------------------------- platform callbacks */

static void p_send(void *ctx, const uint8_t *raw, size_t len)
{
    (void)ctx;
    ble_link_send(raw, len);
}

static bool p_can_tx(void *ctx, uint8_t bus, uint32_t id, const uint8_t data[8], uint8_t dlc)
{
    (void)ctx;
    return can_bus_transmit(bus, id, data, dlc);
}

static bool p_apply_mode(void *ctx, dcx_mode_t mode)
{
    (void)ctx;
    return can_bus_set_mode(mode) == ESP_OK;
}

static void p_random(void *ctx, uint8_t *out, size_t n)
{
    (void)ctx;
    esp_fill_random(out, n); /* hardware RNG; true random while the radio is on */
}

static uint32_t p_now_ms(void *ctx)
{
    (void)ctx;
    return (uint32_t)(esp_timer_get_time() / 1000);
}

static void p_fill_status(void *ctx, dcx_status_t *s)
{
    (void)ctx;
    s->battery_mv = power_battery_mv();
    s->temp_c = power_temperature_c();
    can_bus_counters(&s->rx_errors, &s->tx_errors, &s->bus_state);
}

/* ---------------------------------------------------------------- BLE -> gateway task */

static void on_ble_rx(const uint8_t *raw, size_t len)
{
    gw_event_t ev = {.type = EV_BLE_RX, .len = (uint16_t)len};
    memcpy(ev.data, raw, len);
    if (xQueueSend(s_event_queue, &ev, pdMS_TO_TICKS(20)) != pdTRUE) ESP_LOGW(TAG, "event queue full");
}

static void on_ble_event(ble_link_event_t e, uint16_t value)
{
    gw_event_t ev = {.value = value};
    ev.type = e == BLE_LINK_CONNECTED ? EV_CONNECTED : e == BLE_LINK_DISCONNECTED ? EV_DISCONNECTED : EV_MTU;
    xQueueSend(s_event_queue, &ev, pdMS_TO_TICKS(20));
}

/* ---------------------------------------------------------------- gateway task */

static dcx_target_t select_target(void)
{
#if CONFIG_DCX_BENCH_BUILD
    gpio_config_t io = {.pin_bit_mask = 1ULL << CONFIG_DCX_BENCH_JUMPER_GPIO, .mode = GPIO_MODE_INPUT,
                        .pull_up_en = GPIO_PULLUP_ENABLE};
    gpio_config(&io);
    vTaskDelay(pdMS_TO_TICKS(5));
    if (gpio_get_level(CONFIG_DCX_BENCH_JUMPER_GPIO) == 0) {
        ESP_LOGW(TAG, "BENCH POLICY ACTIVE: all services allowed. Never connect to a vehicle.");
        return DCX_TARGET_BENCH;
    }
#endif
    return DCX_TARGET_VEHICLE;
}

static void gateway_task(void *arg)
{
    (void)arg;
    dcx_target_t target = select_target();
    uint8_t psk[32];
    const uint8_t *key = NULL;
    if (keys_load_psk(psk) == ESP_OK) {
        key = psk;
    } else if (target == DCX_TARGET_BENCH) {
        ESP_LOGW(TAG, "no PSK provisioned: using the public lab key (bench only)");
        key = LAB_PSK;
    } else {
        ESP_LOGE(TAG, "no PSK provisioned: every AUTH will fail. Run firmware/tools/make_psk.py");
    }
    uint32_t caps = DCX_CAP_PASSIVE_CAPTURE | DCX_CAP_DIAG_READ | DCX_CAP_LOG_STORAGE | DCX_CAP_BATTERY_MONITOR |
                    DCX_CAP_CONTROL;
#if CONFIG_DCX_MS_CAN
    caps |= DCX_CAP_DUAL_BUS;
#endif
    dcx_gw_platform_t plat = {p_send, p_can_tx, p_apply_mode, p_random, p_now_ms, p_fill_status, NULL};
    dcx_gw_init(&s_gw, &plat, key, target, FIRMWARE_VERSION, caps);
    memset(psk, 0, sizeof psk);

    uint32_t last_power_ms = 0;
    power_state_t power = POWER_ACTIVE;
    static gw_event_t ev;
    for (;;) {
        if (xQueueReceive(s_event_queue, &ev, pdMS_TO_TICKS(2)) == pdTRUE) {
            switch (ev.type) {
            case EV_BLE_RX:
                dcx_gw_receive(&s_gw, ev.data, ev.len);
                break;
            case EV_CONNECTED:
                dcx_gw_on_connect(&s_gw);
                break;
            case EV_DISCONNECTED:
                dcx_gw_on_disconnect(&s_gw);
                break;
            case EV_MTU:
                dcx_gw_set_mtu(&s_gw, ev.value);
                break;
            }
        }
        dcx_can_record_t rec;
        int budget = 256; /* keep BLE events responsive under heavy bus load */
        while (budget-- > 0 && xQueueReceive(s_can_queue, &rec, 0) == pdTRUE) dcx_gw_on_can(&s_gw, &rec);
        dcx_gw_poll(&s_gw);

        uint32_t now = p_now_ms(NULL);
        if (now - last_power_ms >= 1000) {
            last_power_ms = now;
            uint32_t quiet = s_gw.seen_can ? now - s_gw.last_can_rx_ms : now;
            power_state_t next = power_tick(quiet, s_gw.connected);
            if (next != power) {
                ESP_LOGI(TAG, "power state %d -> %d at %u mV", power, next, power_battery_mv());
                power = next;
                ble_link_set_slow_advertising(power != POWER_ACTIVE);
                /* Parked: CAN off and transceivers in standby. Back to listen-only logging when active. */
                if (power != POWER_ACTIVE && s_gw.mode != DCX_MODE_IDLE && !s_gw.connected) {
                    can_bus_set_mode(DCX_MODE_IDLE);
                } else if (power == POWER_ACTIVE) {
                    can_bus_set_mode((dcx_mode_t)s_gw.mode);
                }
            }
        }
    }
}

void app_main(void)
{
    esp_err_t err = nvs_flash_init(); /* default partition: BLE bonds */
    if (err == ESP_ERR_NVS_NO_FREE_PAGES || err == ESP_ERR_NVS_NEW_VERSION_FOUND) {
        ESP_ERROR_CHECK(nvs_flash_erase());
        err = nvs_flash_init();
    }
    ESP_ERROR_CHECK(err);

    s_can_queue = xQueueCreate(512, sizeof(dcx_can_record_t));
    s_event_queue = xQueueCreate(16, sizeof(gw_event_t));
    ESP_ERROR_CHECK(s_can_queue && s_event_queue ? ESP_OK : ESP_ERR_NO_MEM);

    ESP_ERROR_CHECK(can_bus_init(s_can_queue));
    ESP_ERROR_CHECK(power_init());

    uint8_t mac[6] = {0};
    esp_read_mac(mac, ESP_MAC_BT);
    char name[24];
#if CONFIG_DCX_BENCH_BUILD
    snprintf(name, sizeof name, "DCX-BENCH-%02X%02X", mac[4], mac[5]);
#else
    snprintf(name, sizeof name, "DCX-GW-%02X%02X", mac[4], mac[5]);
#endif
    ESP_ERROR_CHECK(ble_link_init(name, on_ble_rx, on_ble_event));
    xTaskCreate(gateway_task, "dcx_gw", 8192, NULL, 5, NULL);
    ESP_LOGI(TAG, "%s started as %s", FIRMWARE_VERSION, name);
}

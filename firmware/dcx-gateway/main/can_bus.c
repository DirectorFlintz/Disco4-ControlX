/*
 * TWAI (CAN) driver glue for ESP32-C6, written against the ESP-IDF v6.1 on-chip TWAI API
 * (esp_twai.h / esp_twai_onchip.h). Not compiled in this repository's CI: verify on hardware.
 *
 * Classic ESP32 is supported for bench builds only, with HS-CAN as the single bus.
 */
#include "can_bus.h"

#include <string.h>

#include "driver/gpio.h"
#include "esp_check.h"
#include "esp_log.h"
#include "esp_timer.h"
#include "esp_twai.h"
#include "esp_twai_onchip.h"
#include "sdkconfig.h"

/*
 * Vehicle builds are ESP32-C6 only; other targets are denied by default. The classic ESP32 TWAI controller has
 * a silicon fault: it can send dominant error bits in listen-only mode (TWAI_LL_HAS_LOM_DOM_ISSUE in ESP-IDF).
 * ESP-IDF works around it in software, which is good enough for a bench but not for a vehicle bus.
 */
#if !CONFIG_IDF_TARGET_ESP32C6 && !CONFIG_DCX_BENCH_BUILD
#error "Only ESP32-C6 may be built for a vehicle. Add sdkconfig.bench for a bench build on this target."
#endif

static const char *TAG = "can";

typedef struct {
    uint8_t bus;
    uint32_t bitrate;
    gpio_num_t tx;
    gpio_num_t rx;
    gpio_num_t stb;
    twai_node_handle_t node;
    bool listen_only;
    volatile uint8_t state; /* 0 active, 1 warning, 2 passive, 3 bus-off */
} bus_t;

static bus_t s_bus[] = {
    {.bus = 0, .bitrate = 500000, .tx = CONFIG_DCX_HS_TX_GPIO, .rx = CONFIG_DCX_HS_RX_GPIO, .stb = CONFIG_DCX_HS_STB_GPIO},
#if CONFIG_DCX_MS_CAN
    {.bus = 1, .bitrate = 125000, .tx = CONFIG_DCX_MS_TX_GPIO, .rx = CONFIG_DCX_MS_RX_GPIO, .stb = CONFIG_DCX_MS_STB_GPIO},
#endif
};
#define BUS_COUNT ((int)(sizeof s_bus / sizeof s_bus[0]))
static QueueHandle_t s_rx_queue;
static dcx_mode_t s_mode = DCX_MODE_IDLE;

static bool on_rx_done(twai_node_handle_t handle, const twai_rx_done_event_data_t *edata, void *user_ctx)
{
    (void)edata;
    bus_t *b = user_ctx;
    uint8_t buf[8];
    twai_frame_t f = {.buffer = buf, .buffer_len = sizeof buf};
    BaseType_t woken = pdFALSE;
    if (twai_node_receive_from_isr(handle, &f) == ESP_OK) {
        dcx_can_record_t r = {
            .ts_us = (uint32_t)esp_timer_get_time(),
            .can_id = f.header.id,
            .extended = f.header.ide,
            .bus = b->bus,
            .dlc = f.header.rtr ? 0 : (f.header.dlc > 8 ? 8 : (uint8_t)f.header.dlc),
        };
        memcpy(r.data, buf, r.dlc);
        xQueueSendFromISR(s_rx_queue, &r, &woken); /* drops the frame when the queue is full */
    }
    return woken == pdTRUE;
}

static bool on_state_change(twai_node_handle_t handle, const twai_state_change_event_data_t *edata, void *user_ctx)
{
    (void)handle;
    bus_t *b = user_ctx;
    b->state = (uint8_t)edata->new_sta;
    return false;
}

static void transceiver_standby(bus_t *b, bool standby)
{
    if (b->stb >= 0) gpio_set_level(b->stb, standby ? 1 : 0);
}

static void bus_stop(bus_t *b)
{
    if (!b->node) return;
    twai_node_disable(b->node);
    twai_node_delete(b->node);
    b->node = NULL;
}

static esp_err_t bus_start(bus_t *b, bool listen_only)
{
    if (b->node && b->listen_only == listen_only) return ESP_OK;
    bus_stop(b);
    twai_onchip_node_config_t cfg = {
        .io_cfg.tx = b->tx,
        .io_cfg.rx = b->rx,
        .io_cfg.quanta_clk_out = GPIO_NUM_NC,
        .io_cfg.bus_off_indicator = GPIO_NUM_NC,
        .bit_timing.bitrate = b->bitrate,
        .tx_queue_depth = 8,
        .fail_retry_cnt = 3, /* never retry forever on a bus that does not acknowledge */
        .flags.enable_listen_only = listen_only,
    };
    ESP_RETURN_ON_ERROR(twai_new_node_onchip(&cfg, &b->node), TAG, "create node %u", b->bus);
    twai_event_callbacks_t cbs = {.on_rx_done = on_rx_done, .on_state_change = on_state_change};
    ESP_RETURN_ON_ERROR(twai_node_register_event_callbacks(b->node, &cbs, b), TAG, "callbacks");
    transceiver_standby(b, false);
    ESP_RETURN_ON_ERROR(twai_node_enable(b->node), TAG, "enable node %u", b->bus);
    b->listen_only = listen_only;
    ESP_LOGI(TAG, "bus %u up at %lu bit/s, %s", b->bus, (unsigned long)b->bitrate,
             listen_only ? "listen-only" : "normal");
    return ESP_OK;
}

esp_err_t can_bus_init(QueueHandle_t rx_queue)
{
    s_rx_queue = rx_queue;
    for (int i = 0; i < BUS_COUNT; i++) {
        if (s_bus[i].stb < 0) continue;
        gpio_config_t io = {.pin_bit_mask = 1ULL << s_bus[i].stb, .mode = GPIO_MODE_OUTPUT};
        ESP_RETURN_ON_ERROR(gpio_config(&io), TAG, "stb gpio");
        transceiver_standby(&s_bus[i], true);
    }
    return ESP_OK;
}

esp_err_t can_bus_set_mode(dcx_mode_t mode)
{
    esp_err_t err = ESP_OK;
    switch (mode) {
    case DCX_MODE_IDLE:
        for (int i = 0; i < BUS_COUNT; i++) {
            bus_stop(&s_bus[i]);
            transceiver_standby(&s_bus[i], true);
        }
        break;
    case DCX_MODE_PASSIVE:
        err = bus_start(&s_bus[0], true);
        for (int i = 1; err == ESP_OK && i < BUS_COUNT; i++) err = bus_start(&s_bus[i], true);
        break;
    case DCX_MODE_DIAG_READ:
        err = bus_start(&s_bus[0], false);
        for (int i = 1; err == ESP_OK && i < BUS_COUNT; i++) err = bus_start(&s_bus[i], true);
        break;
    }
    if (err == ESP_OK) s_mode = mode;
    return err;
}

bool can_bus_transmit(uint8_t bus, uint32_t id, const uint8_t data[8], uint8_t dlc)
{
    bus_t *b = &s_bus[0];
    if (bus != 0 || s_mode != DCX_MODE_DIAG_READ || !b->node || b->listen_only || id > 0x7FF || dlc > 8) return false;
    /* The driver keeps a pointer to the frame until transmission completes. */
    static uint8_t tx_buf[8];
    static twai_frame_t tx_frame;
    memcpy(tx_buf, data, sizeof tx_buf);
    tx_frame = (twai_frame_t){.header.id = id, .header.ide = false, .buffer = tx_buf, .buffer_len = dlc};
    if (twai_node_transmit(b->node, &tx_frame, 20) != ESP_OK) return false;
    return twai_node_transmit_wait_all_done(b->node, 50) == ESP_OK;
}

void can_bus_counters(uint16_t *rx_errors, uint16_t *tx_errors, uint8_t *bus_state)
{
    *rx_errors = 0;
    *tx_errors = 0;
    *bus_state = s_bus[0].node ? s_bus[0].state : 0xFF;
    twai_node_status_t st;
    twai_node_record_t rec;
    if (s_bus[0].node && twai_node_get_info(s_bus[0].node, &st, &rec) == ESP_OK) {
        *rx_errors = st.rx_error_count;
        *tx_errors = st.tx_error_count;
    }
}

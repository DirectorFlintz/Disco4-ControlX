#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "esp_err.h"

typedef enum { BLE_LINK_CONNECTED, BLE_LINK_DISCONNECTED, BLE_LINK_MTU } ble_link_event_t;

/* Both callbacks run in the NimBLE host task: copy the data and hand it to the gateway task. */
typedef void (*ble_link_rx_cb_t)(const uint8_t *raw, size_t len);
typedef void (*ble_link_event_cb_t)(ble_link_event_t ev, uint16_t value);

esp_err_t ble_link_init(const char *name, ble_link_rx_cb_t rx_cb, ble_link_event_cb_t ev_cb);
/* Sends one encoded DCX frame as a notification. Waits briefly when the stack is out of buffers. */
bool ble_link_send(const uint8_t *raw, size_t len);
/* Slow advertising while parked (Apple-recommended 1022.5 ms), fast otherwise (152.5 ms). */
void ble_link_set_slow_advertising(bool slow);

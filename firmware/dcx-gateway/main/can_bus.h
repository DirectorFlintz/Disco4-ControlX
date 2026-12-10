#pragma once

#include <stdbool.h>
#include <stdint.h>

#include "dcx_link.h"
#include "esp_err.h"
#include "freertos/FreeRTOS.h"
#include "freertos/queue.h"

/* Bus 0 = HS-CAN (500 kbit/s, OBD pins 6/14), bus 1 = MS-CAN (125 kbit/s, OBD pins 3/11). */
esp_err_t can_bus_init(QueueHandle_t rx_queue);
/* IDLE: both controllers off, transceivers in standby. PASSIVE: both listen-only.
 * DIAG_READ: HS-CAN in normal mode (transmit allowed), MS-CAN stays listen-only. */
esp_err_t can_bus_set_mode(dcx_mode_t mode);
/* Transmits one classic 11-bit frame on HS-CAN. Fails in every mode except DIAG_READ. */
/* Bus 0 only, DIAG_READ only, 11-bit only, dlc 0-8. */
bool can_bus_transmit(uint8_t bus, uint32_t id, const uint8_t data[8], uint8_t dlc);
void can_bus_counters(uint16_t *rx_errors, uint16_t *tx_errors, uint8_t *bus_state);

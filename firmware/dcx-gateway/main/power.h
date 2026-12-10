#pragma once

#include <stdbool.h>
#include <stdint.h>

#include "esp_err.h"

typedef enum { POWER_ACTIVE = 0, POWER_PARKED = 1, POWER_DEEP_PARK = 2 } power_state_t;

esp_err_t power_init(void);
uint16_t power_battery_mv(void);
int8_t power_temperature_c(void);
/* Call once per second. Returns the state the gateway should be in. Deep sleep only happens
 * when CONFIG_DCX_ENABLE_DEEP_SLEEP is set (off by default until rest current is measured). */
power_state_t power_tick(uint32_t ms_since_last_can_frame, bool client_connected);

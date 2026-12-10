#pragma once

#include <stdint.h>

#include "esp_err.h"

/* Loads the 32-byte pre-shared key from the "dcxkeys" NVS partition (namespace "dcx", key "psk").
 * Provision it with firmware/tools/make_psk.py. */
esp_err_t keys_load_psk(uint8_t out[32]);

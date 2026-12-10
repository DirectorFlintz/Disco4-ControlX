#include "keys.h"

#include "nvs.h"
#include "nvs_flash.h"

esp_err_t keys_load_psk(uint8_t out[32])
{
    esp_err_t err = nvs_flash_init_partition("dcxkeys");
    if (err != ESP_OK) return err;
    nvs_handle_t h;
    err = nvs_open_from_partition("dcxkeys", "dcx", NVS_READONLY, &h);
    if (err != ESP_OK) return err;
    size_t len = 32;
    err = nvs_get_blob(h, "psk", out, &len);
    nvs_close(h);
    if (err == ESP_OK && len != 32) err = ESP_ERR_INVALID_SIZE;
    return err;
}

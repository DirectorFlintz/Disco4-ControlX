/*
 * Battery monitoring and park logic. Thresholds come from docs/research/02-ios-ble-maskinvare.md:
 *   active:     battery > 13.2 V (charging) or CAN traffic
 *   parked:     < 13.0 V for 5 min and no CAN traffic for 2 min -> CAN off, transceivers in standby,
 *               slow BLE advertising
 *   deep park:  < 12.2 V -> optional deep sleep, wake on CAN wake-up (transceiver RXD on LP GPIO) or timer
 * Not compiled in this repository's CI: verify against ESP-IDF v6.1 and measure on the bench.
 */
#include "power.h"

#include "esp_adc/adc_cali.h"
#include "esp_adc/adc_cali_scheme.h"
#include "esp_adc/adc_oneshot.h"
#include "esp_log.h"
#include "esp_sleep.h"
#include "sdkconfig.h"
#include "soc/soc_caps.h"
#if SOC_TEMP_SENSOR_SUPPORTED
#include "driver/temperature_sensor.h"
#endif

static const char *TAG = "power";
#define TEMPERATURE_UNKNOWN (-128) /* STATUS temp_c, spec/dcx-link-v1.md */

static adc_oneshot_unit_handle_t s_adc;
static adc_cali_handle_t s_cali;
#if SOC_TEMP_SENSOR_SUPPORTED
static temperature_sensor_handle_t s_tsens;
#endif
static uint16_t s_battery_mv;
static uint32_t s_low_for_s;
static power_state_t s_state = POWER_ACTIVE;

static esp_err_t create_calibration(void)
{
#if ADC_CALI_SCHEME_CURVE_FITTING_SUPPORTED
    adc_cali_curve_fitting_config_t cali = {
        .unit_id = ADC_UNIT_1,
        .chan = (adc_channel_t)CONFIG_DCX_VBAT_ADC_CHANNEL,
        .atten = ADC_ATTEN_DB_12,
        .bitwidth = ADC_BITWIDTH_DEFAULT,
    };
    return adc_cali_create_scheme_curve_fitting(&cali, &s_cali);
#elif ADC_CALI_SCHEME_LINE_FITTING_SUPPORTED
    adc_cali_line_fitting_config_t cali = {
        .unit_id = ADC_UNIT_1,
        .atten = ADC_ATTEN_DB_12,
        .bitwidth = ADC_BITWIDTH_DEFAULT,
    };
    return adc_cali_create_scheme_line_fitting(&cali, &s_cali);
#else
    return ESP_ERR_NOT_SUPPORTED;
#endif
}

esp_err_t power_init(void)
{
    adc_oneshot_unit_init_cfg_t unit = {.unit_id = ADC_UNIT_1};
    esp_err_t err = adc_oneshot_new_unit(&unit, &s_adc);
    if (err != ESP_OK) return err;
    adc_oneshot_chan_cfg_t ch = {.atten = ADC_ATTEN_DB_12, .bitwidth = ADC_BITWIDTH_DEFAULT};
    err = adc_oneshot_config_channel(s_adc, (adc_channel_t)CONFIG_DCX_VBAT_ADC_CHANNEL, &ch);
    if (err != ESP_OK) return err;
    if (create_calibration() != ESP_OK) {
        ESP_LOGW(TAG, "no ADC calibration: battery voltage is approximate");
        s_cali = NULL;
    }
#if SOC_TEMP_SENSOR_SUPPORTED
    temperature_sensor_config_t ts = TEMPERATURE_SENSOR_CONFIG_DEFAULT(-10, 80);
    if (temperature_sensor_install(&ts, &s_tsens) == ESP_OK) temperature_sensor_enable(s_tsens);
#endif
    return ESP_OK;
}

static uint16_t read_battery_mv(void)
{
    int raw = 0, mv = 0;
    if (adc_oneshot_read(s_adc, (adc_channel_t)CONFIG_DCX_VBAT_ADC_CHANNEL, &raw) != ESP_OK) return 0;
    if (s_cali && adc_cali_raw_to_voltage(s_cali, raw, &mv) == ESP_OK) {
        /* calibrated pin voltage */
    } else {
        mv = raw * 3300 / 4095;
    }
    long vbat = (long)mv * CONFIG_DCX_VBAT_DIVIDER_X1000 / 1000;
    return (uint16_t)(vbat > 65535 ? 65535 : vbat);
}

uint16_t power_battery_mv(void) { return s_battery_mv; }

int8_t power_temperature_c(void)
{
#if SOC_TEMP_SENSOR_SUPPORTED
    float c = 0;
    if (s_tsens && temperature_sensor_get_celsius(s_tsens, &c) == ESP_OK) return (int8_t)c;
#endif
    return TEMPERATURE_UNKNOWN;
}

static void enter_deep_sleep(void)
{
#if CONFIG_DCX_ENABLE_DEEP_SLEEP
    ESP_LOGW(TAG, "deep park at %u mV: sleeping", s_battery_mv);
    /* Wake when a transceiver reports bus activity (RXD low) or after 30 min to re-check the battery. */
    uint64_t mask = 1ULL << CONFIG_DCX_HS_RX_GPIO;
#if CONFIG_DCX_MS_CAN
    mask |= 1ULL << CONFIG_DCX_MS_RX_GPIO;
#endif
#if CONFIG_IDF_TARGET_ESP32
    esp_sleep_enable_ext1_wakeup_io(mask, ESP_EXT1_WAKEUP_ALL_LOW); /* one pin: same as "any" */
#else
    esp_sleep_enable_ext1_wakeup_io(mask, ESP_EXT1_WAKEUP_ANY_LOW);
#endif
    esp_sleep_enable_timer_wakeup(30ULL * 60ULL * 1000000ULL);
    esp_deep_sleep_start();
#endif
}

power_state_t power_tick(uint32_t ms_since_last_can_frame, bool client_connected)
{
    /* Light filtering: 1/4 new sample. */
    uint16_t sample = read_battery_mv();
    s_battery_mv = s_battery_mv == 0 ? sample : (uint16_t)((3u * s_battery_mv + sample) / 4u);
    bool bus_quiet = ms_since_last_can_frame >= (uint32_t)CONFIG_DCX_BUS_QUIET_S * 1000u;
    /* Below 6 V the divider is missing or the ADC failed: never park or sleep on voltage alone then. */
    bool valid = s_battery_mv >= 6000;

    if ((valid && s_battery_mv >= CONFIG_DCX_WAKE_MV) || !bus_quiet || client_connected) {
        s_low_for_s = 0;
        s_state = POWER_ACTIVE;
        return s_state;
    }
    if (!valid || s_battery_mv < CONFIG_DCX_PARK_MV) s_low_for_s++;
    if (s_low_for_s < (uint32_t)CONFIG_DCX_PARK_DELAY_S) return s_state;

    if (valid && s_battery_mv < CONFIG_DCX_DEEP_PARK_MV) {
        s_state = POWER_DEEP_PARK;
        enter_deep_sleep();
    } else {
        s_state = POWER_PARKED;
    }
    return s_state;
}

idf_component_register(SRCS "main.c" "can_bus.c" "ble_link.c" "power.c" "keys.c"
                       INCLUDE_DIRS "."
                       PRIV_REQUIRES dcx_core esp_driver_twai esp_driver_gpio esp_adc esp_driver_tsens bt nvs_flash
                                     esp_timer esp_hw_support)

# Same strictness as firmware/host-tests for our own code.
target_compile_options(${COMPONENT_LIB} PRIVATE -Wall -Wextra -Werror -Wshadow)

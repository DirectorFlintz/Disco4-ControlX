# Portable protocol, policy and ISO-TP core. Also built on the host by firmware/host-tests.
idf_component_register(SRCS "src/dcx_link.c" "src/dcx_policy.c" "src/dcx_isotp.c" "src/dcx_gateway.c"
                            "src/dcx_control.c" "src/dcx_control_catalog.c"
                            "src/dcx_sha256.c"
                       INCLUDE_DIRS "include")

# Public: the size is part of dcx_gateway_t, so every user must see the same value.
if(CONFIG_DCX_LOG_CAPACITY)
    target_compile_definitions(${COMPONENT_LIB} PUBLIC DCX_LOG_CAPACITY=${CONFIG_DCX_LOG_CAPACITY})
endif()

# Same strictness as firmware/host-tests.
target_compile_options(${COMPONENT_LIB} PRIVATE -Wall -Wextra -Werror -Wshadow -Wconversion -Wno-sign-conversion)

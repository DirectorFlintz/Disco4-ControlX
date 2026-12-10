# Portable protocol, policy and ISO-TP core. Also built on the host by firmware/host-tests.
idf_component_register(SRCS "src/dcx_link.c" "src/dcx_policy.c" "src/dcx_isotp.c" "src/dcx_gateway.c"
                            "src/dcx_sha256.c"
                       INCLUDE_DIRS "include")

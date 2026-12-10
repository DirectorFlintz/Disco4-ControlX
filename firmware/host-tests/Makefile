# Host tests for the portable gateway core. Run: make -C firmware/host-tests
CORE := ../dcx-gateway/components/dcx_core
CC ?= cc
CFLAGS := -std=c11 -Wall -Wextra -Werror -Wshadow -Wconversion -Wno-sign-conversion -O1 -g \
          -fsanitize=address,undefined -I$(CORE)/include -I. -DDCX_RX_MAX=8192 -DDCX_LOG_CAPACITY=256
SRCS := test_main.c $(wildcard $(CORE)/src/*.c)

.PHONY: test clean
test: dcx_host_tests
	./dcx_host_tests

dcx_host_tests: $(SRCS) $(wildcard $(CORE)/include/*.h) test_vectors.h
	$(CC) $(CFLAGS) -o $@ $(SRCS)

test_vectors.h:
	cd ../../lab && python3 -m dcxlab vectors

clean:
	rm -f dcx_host_tests

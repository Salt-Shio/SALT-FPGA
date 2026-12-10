# Cross compile transfer_test for the KV260 (aarch64) in WSL: make
CROSS_COMPILE ?= aarch64-linux-gnu-
CC := $(CROSS_COMPILE)gcc
CFLAGS := -Wall -Wextra -O2 -std=gnu11

transfer_test: transfer_test.c
	$(CC) $(CFLAGS) -o $@ $<

clean:
	rm -f transfer_test

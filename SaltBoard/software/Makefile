# Cross compile net_test for the KV260 (aarch64) in WSL: make
CROSS_COMPILE ?= aarch64-linux-gnu-
CC := $(CROSS_COMPILE)gcc
CFLAGS := -Wall -Wextra -O2 -std=gnu11

net_test: net_test.c
	$(CC) $(CFLAGS) -o $@ $<

clean:
	rm -f net_test

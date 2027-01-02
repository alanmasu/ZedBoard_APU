# apu-stream: test of O_NONBLOCK and poll() on /dev/apu, built into out/.
# CROSS_COMPILE as in sw/config.sh.
CROSS_COMPILE ?= arm-linux-gnueabihf-

# -static: the libc of the root filesystem is older than that of the cross
# compiler, which a dynamic program would need (GLIBC_2.34 not found).
# -I../../uapi: apu.h, shared with the driver
out/apu-stream: src/apu-stream.c ../../uapi/apu.h
	mkdir -p out
	$(CROSS_COMPILE)gcc -Wall -O2 -static -I../../uapi -o $@ src/apu-stream.c

clean:
	rm -rf out

.PHONY: clean

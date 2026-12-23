# Dual Makefile: kbuild reads it when KERNELRELEASE is set (the obj-m line),
# make reads it otherwise (the targets below).
# KDIR is the kernel build directory: 'make modules' of the product passes
# the O= of its kernel build, out/sw/linux or LINUX_BUILD_DIR of .env.

ifneq ($(KERNELRELEASE),)

obj-m := example_ip.o

else

KDIR ?= ../../../../out/sw/linux
ARCH ?= arm
CROSS_COMPILE ?= arm-linux-gnueabihf-

.PHONY: all clean

all:
	$(MAKE) -C $(KDIR) M=$(CURDIR) ARCH=$(ARCH) CROSS_COMPILE=$(CROSS_COMPILE) modules

clean:
	$(MAKE) -C $(KDIR) M=$(CURDIR) ARCH=$(ARCH) clean

endif

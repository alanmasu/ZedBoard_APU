# Rules of the product, read at the end of the Makefile of the template (see
# TEMPLATE_README.md, "Rules of the product: local.mk").

# The headers of the shaders (shaders/*/Makefile, outputs in out/shaders/)
# are made before every target that can create the Vivado project, because
# Vivado disables with no error a testbench whose header is missing, and
# before the builds of the Vitis applications that include them.
sim project sync vitis vitis_build: shaders

# The git filter vitis-paths puts the path of the clone back into the files of
# the Vitis workspace, and only 'make hooks' configures it: without it, after a
# clone the Vitis builds fail. Until the template does it, the Vitis targets
# install the hooks first, as 'make project' does.
vitis vitis_build: hooks

shaders:
	$(MAKE) -C shaders/tests
	$(MAKE) -C shaders/examples

clean clean_force: shaders_clean

shaders_clean:
	rm -rf out/shaders

# make sim_rerun SIMSET=<name>: simulates a simulation set again with the
# scripts that Vivado wrote into its directory at the last 'make sim', without
# opening Vivado (about 2 minutes saved): compile and elaborate are
# incremental, so a change to the testbench or the RTL costs seconds. The
# scripts know only the files and settings of that 'make sim': after a change
# to the simulation set, a block design or the list of files, run 'make sim'
# again. Until the template has such a target (proposed to it).
SIM_TOP ?= APU_tb
SIM_XSIM_DIR = hw/vivado/zedboard_apu.sim/$(SIMSET)/behav/xsim

sim_rerun: shaders
	@if [ -z "$(SIMSET)" ]; then \
		echo "sim_rerun: give the simulation set, SIMSET=<name>"; \
		exit 1; \
	fi
	@if [ ! -f $(SIM_XSIM_DIR)/elaborate.sh ]; then \
		echo "sim_rerun: no scripts in $(SIM_XSIM_DIR): run 'make sim SIMSET=$(SIMSET)' first"; \
		exit 1; \
	fi
	cd $(SIM_XSIM_DIR) && ./compile.sh
	cd $(SIM_XSIM_DIR) && ./elaborate.sh
	cd $(SIM_XSIM_DIR) && xsim $(SIM_TOP)_behav --runall --log rerun.log
	@if grep -q 'TEST PASSED' $(SIM_XSIM_DIR)/rerun.log; then \
		echo "$(SIMSET): TEST PASSED"; \
	else \
		echo "$(SIMSET): no TEST PASSED in $(SIM_XSIM_DIR)/rerun.log"; \
		exit 1; \
	fi

.PHONY: shaders shaders_clean sim_rerun

# Driver of the APU, not packaged: built against the kernel of
# 'make linux_kernel' and copied to the SD card, which the template does only
# for hw/ip/*/linux-driver/. Until the template does it (its issue #13).
# CROSS_COMPILE as in sw/config.sh.
LINUX_KDIR = $(abspath $(or $(LINUX_BUILD_DIR),out/sw/linux))

linux_sd: linux_driver_apu linux_apps

# shaders: the driver includes out/shaders/examples/example_mix.h
linux_driver_apu: linux_kernel shaders
	$(MAKE) -C sw/drivers/apu KDIR=$(LINUX_KDIR) ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf-
	mkdir -p out/sd-card
	cp sw/drivers/apu/apu.ko out/sd-card/

# Applications of sw/apps/: each one builds into its out/ with its Makefile,
# then the result is copied to the SD card
linux_apps:
	$(MAKE) -C sw/apps/apu-stream CROSS_COMPILE=arm-linux-gnueabihf-
	mkdir -p out/sd-card
	cp sw/apps/apu-stream/out/apu-stream out/sd-card/

linux_clean: linux_driver_apu_clean linux_apps_clean

linux_driver_apu_clean:
	$(MAKE) -C sw/drivers/apu KDIR=$(LINUX_KDIR) clean

linux_apps_clean:
	$(MAKE) -C sw/apps/apu-stream clean

.PHONY: linux_driver_apu linux_driver_apu_clean linux_apps linux_apps_clean

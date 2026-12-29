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

.PHONY: shaders shaders_clean

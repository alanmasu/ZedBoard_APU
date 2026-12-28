# Assembles every test shader of this folder (test_<name>.shader) into
# out/shaders/tests/:
#   <name>.hex   the words of the shader, for disassemble.py
#   <name>.svh   SystemVerilog header for the testbenches
#   <name>.h     C header for the bare-metal applications
# local.mk runs it before the targets that create the Vivado project or build
# the Vitis applications.

# The root of the repository, as an absolute path: Python warns about the
# environment of tools/activate when it is reached through ../..
ROOT := $(abspath ../..)
ASSEMBLER := $(ROOT)/tools/shader-toolchain/assembler.py
OUT := $(ROOT)/out/shaders/tests

# A change to the toolchain assembles every shader again
TOOLCHAIN := $(wildcard $(ROOT)/tools/shader-toolchain/*.py) $(ROOT)/tools/shader-toolchain/isa.yaml

# The Python environment created by tools/activate. PYTHONHOME and PYTHONPATH
# are removed because Vitis sets them for its own Python, and the build of a
# Vitis application can run this Makefile.
PYTHON_ENV := $(ROOT)/pyEnv/bin/python3
PYTHON := env -u PYTHONHOME -u PYTHONPATH $(PYTHON_ENV)

ifeq ($(wildcard $(PYTHON_ENV)),)
$(error Missing pyEnv/: run tools/activate first)
endif

SHADERS := $(basename $(wildcard *.shader))
HEX := $(patsubst %,$(OUT)/%.hex,$(SHADERS))
SV_HEADERS := $(patsubst %,$(OUT)/%.svh,$(SHADERS))
C_HEADERS := $(patsubst %,$(OUT)/%.h,$(SHADERS))

all: $(HEX) $(SV_HEADERS) $(C_HEADERS)

# Runs when the shader or the toolchain changes. The assembler always writes
# the .hex, which is the file make looks at, and the headers only if they
# change, so that what includes them is not compiled again.
$(OUT)/%.hex: %.shader $(TOOLCHAIN)
	mkdir -p $(OUT)
	$(PYTHON) $(ASSEMBLER) $< -o $@ --emit-svh $(OUT)/$*.svh --emit-params $(OUT)/$*.h

# Run only when a header is missing: after "|" the .hex is made first, but
# its date does not count, so a header older than its .hex is not made again.
# The header is still missing only if someone deleted it by hand.
$(OUT)/%.svh: | $(OUT)/%.hex
	if [ ! -f $@ ]; then \
		$(PYTHON) $(ASSEMBLER) $*.shader -o $(OUT)/$*.hex --emit-svh $@; \
	fi

$(OUT)/%.h: | $(OUT)/%.hex
	if [ ! -f $@ ]; then \
		$(PYTHON) $(ASSEMBLER) $*.shader -o $(OUT)/$*.hex --emit-params $@; \
	fi

.PHONY: all

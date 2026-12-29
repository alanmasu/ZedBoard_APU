# ZedBoard APU

Audio on the ZedBoard (Zynq-7000) with the Audio Processing Unit (APU) in the programmable logic, driven by Linux on the ARM cores.

The APU is a shader-programmed audio unit: it captures and plays audio through the ADAU1761 codec of the board, in grains of 256 samples, and processes it with small programs (shaders) loaded by the software. This project ports it into a versioned Vivado project, extends it with an AXI4-Lite interface and an interrupt, packages it as an IP, and adds a Linux driver and a user-space application.

> **Status: in development.** The work is tracked in the [ZedBoard_APU project](https://github.com/users/alanmasu/projects/13) and in the milestones of this repository.

## Credits

The APU was designed by Federico G. Rubino and Daniele Mazzon, and is reused in this project.

| Part | Origin | Commit |
|---|---|---|
| APU RTL, catalog IPs and shader toolchain | https://github.com/Federico-Rubino/Audio-Processing-Unit | `9f1faf9` (`main`) |
| Same, as copied | https://github.com/alanmasu/Audio-Processing-Unit (fork) | `0d11efe` |
| ADAU1761 interface (`zedboard_audio/`) | https://github.com/ems-kl/zedboard_audio | `5abed07` |

- The fork adds two commits on top of `9f1faf9`: `2bc473e` slices the a-ram addresses to the 15 address bits of the `aram_bram` IP and turns a stray `.` line of `audio_in_unit.vhd` into a comment; `0d11efe` changes only the build scripts of the original project, which are not copied.
- The shader toolchain (`tools/shader-toolchain/`) is `software/shader-toolchain/` of the fork, without its examples and generated files. Its example shaders are in `shaders/examples/`, renamed `example_<name>.shader`, with one comment line added on how the demo firmware uses them.
- `zedboard_audio` was written by the Microelectronic Systems Design Research Group of TU Kaiserslautern, from the Zedboard Audio design of Mike Field. In the original repository it is a git submodule; only its `hdl/` files are copied, without the testbench.
- Neither repository has a license file.

## Layout

| Path | Content |
|---|---|
| `hw/src/hdl/apu/` | APU RTL: top entity `APU`, packages and control unit, with `audioIO/`, `memory_controller/` (a-ram multiplexer and BMU), `vpu/` and `zedboard_audio/` |
| `hw/src/ip/` | catalog IPs of the APU: `aram_bram`, `instr_bram`, `vpu_dsp` |
| `shaders/examples/` | example shaders of the demo firmware of the original project, as sources |
| `shaders/tests/` | shaders of the tests, for the testbenches and the bare-metal applications |
| `local.mk` | rules of the product added to the `Makefile` of the template: the build of the shaders |
| `tools/shader-toolchain/` | assembler and disassembler of the shaders; `tools/activate` creates its Python environment in `pyEnv/` |

The folders under `hw/src/hdl/apu/` keep the names of `hardware/src/apu/` of the original repository, with `bmu/` merged into `memory_controller/`. All APU files are VHDL 2008 except `APU.vhd`.

The shaders are built into `out/shaders/`, never committed. Every `.shader` of `shaders/tests/` gives `out/shaders/tests/<name>.hex` (for `disassemble.py`), `<name>.svh` for the testbenches and `<name>.h` for the bare-metal applications; every `.shader` of `shaders/examples/` gives `out/shaders/examples/<name>.hex` and `<name>.h`. A header holds the words to write in `shader_mem` (`<NAME>_LEN` of them) and the position in `param_mem` of every parameter, all prefixed with the name of the shader; the application decides where to load a shader and when to run it. `local.mk` builds them before every target that can create the Vivado project and before the Vitis builds, and rewrites a header only when it changes.

## Build

The repository follows the Vivado product template: commands, project snapshot, Linux and bare-metal flows are described in [TEMPLATE_README.md](TEMPLATE_README.md). The project uses Vivado 2025.1 (`hw/VIVADO_VERSION`).

After a clone, create the Python environment of the shader toolchain, then the project and the bare-metal applications (`out/vitis/BOOT.bin`):

```bash
tools/activate
make project
make vitis_build
```

The shaders can also be built on their own:

```bash
make shaders
```

Contributions follow [CONTRIBUTING.md](CONTRIBUTING.md).

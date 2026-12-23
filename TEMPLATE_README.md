# Vivado product template

Starting point for a product built around a Vivado design. The repository holds only what cannot be regenerated: RTL, testbenches, constraints, IP packages, and a snapshot of the Vivado project written as Tcl. The project in `hw/vivado/` is always generated from them.

> **Status: work in progress.** Tested with Vivado 2021.2 and 2025.1, also from a fresh clone: project creation, export and recreation from the snapshot, the project after a pull (`make sync`), IP packaging and release, simulation, build up to the `.xsa` with the commit in `USR_ACCESS`, delivery of the hardware to the software, git hooks, the Linux part (tested on the ZedBoard with kernel 5.15 and 6.12: boot, device tree, example driver) and the build of the Vitis workspace. Windows is not tested.

## Layout

```
.
├── Makefile                 batch entry point, one prj:: command per target
├── CONTRIBUTING.md          rules of the product: issues, commits, branches, areas
├── .env.example             local settings template (.env is never committed)
├── local.mk                 optional: rules of the product added to the Makefile (see "Rules of the product")
├── hooks/                   checks run before every commit, and their installer
├── sw/                     Linux built by hand from the .xsa (see "Linux")
│   ├── config.sh            versions and options of the Linux part: tags, defconfigs, rootfs
│   ├── hw/                  the hardware delivered to the software by 'make update_xsa': <project>.xsa, committed
│   ├── VIVADO_VERSION       written at the first build of the Linux part, then committed
│   ├── dts/system-user.dtsi hand-written device tree additions
│   ├── kernel/config.fragment  kernel options on top of the defconfig
│   ├── vitis/               Vitis workspace of the bare-metal part, if any: only what Vitis cannot recreate is committed
│   └── scripts/             build.sh and the scripts of its two backends (xsct, Vitis)
├── hw/
│   ├── project.tcl          settings the GUI does not know: IP vendor, jobs, oldest
│   │                        Vivado; part, board and top only for the first creation
│   ├── VIVADO_VERSION       written at the first 'make project', then committed
│   ├── scripts/             the prj:: commands; prj.tcl loads them, run.tcl runs one in batch
│   ├── src/
│   │   ├── vivado_project.tcl  snapshot of the project, written by prj::export
│   │   ├── hdl/             project RTL; stage-A IPs in hdl/<ip>/, testbenches in hdl/<ip>/sim/
│   │   ├── constr/          .xdc files
│   │   ├── sim/             project-level testbenches (simulation set sim_1)
│   │   └── ip/              catalog IPs used outside a block design: <ip>/<ip>.xci
│   ├── ip/                  stage-B IPs, packaged inside this project
│   │   └── example_ip/      example: hdl/, sim/, linux-driver/; component.xml and xgui/ once packaged
│   ├── ip_ext/              stage-C IPs, one git submodule each
│   └── vivado/              GENERATED
├── work/                    GENERATED: working directory of Vivado and xsct (.Xil/, logs)
└── out/                     GENERATED: hw/ (.bit, .xsa), sim/, ip_edit/, sw/, sd-card/
```

## Requirements

- Vivado 2019.2 or newer, with its settings script sourced so that `vivado` is in the PATH (`settings64.sh` on Linux, `settings64.bat` on Windows).
- GNU make and bash. Tested on Linux only; Windows with MSYS2 is untested (see [Windows](#windows)).
- git.
- A path without spaces for the product: make splits words at spaces, so the recipes would break, and the `Makefile` refuses to run in such a path.
- For the Linux part: see [Linux](#linux).

## Commands: from the shell or from the GUI

Every operation is a Tcl command in the `prj::` namespace. The Makefile runs it in a batch Vivado; inside the GUI the same command runs in the Tcl console, on the project that is already open, without closing the GUI.

| Make target | GUI Tcl console | What it does |
|---|---|---|
| `make project` | `prj::create` | install the git hooks, create `hw/vivado/`; `make vivado`, `export`, `synth`, `bitstream` and `xsa` do it first when `hw/vivado/` does not exist |
| `make vivado` | | open the GUI, with the `prj::` commands already loaded |
| `make export [FORCE=1\|DISCARD_LOCAL=1]` | `prj::export ?-force\|-discard-local?` | save the project into `hw/src/vivado_project.tcl`; refuses to replace a snapshot that changed since the project was created or exported (see [After a pull](#after-a-pull-the-project-and-the-snapshot)) |
| `make sync [KEEP_LOCAL=1\|DISCARD_LOCAL=1]` | `prj::sync ?-discard-local?` | create `hw/vivado/` again if the snapshot changed; `make vivado`, `synth`, `bitstream` and `xsa` run it first |
| `make ip [IP=name] [VERSION=M.m]` | `prj::ip ?name? ?M.m?` | repackage IPs, upgrade their instances, export |
| | `prj::package_ip name ?M.m?` | package one IP, nothing else |
| `make sim [SIMSET=name] [GUI=1]` | `prj::sim ?simset?` | simulate a simulation set of the project, by default the active one; `GUI=1` opens the GUI and simulates there |
| `make sim_all [RESULTS=dir]` | `prj::sim_all ?dir?` | simulate every simulation set of the project in one session, with the log and the result of each one in `out/sim_all/` (see [Simulation](#simulation)) |
| `make sim_ip [IP=name]` | `prj::sim_ip ?name?` | run IP testbenches with xsim on the RTL, without the project |
| `make regen_pkg [SIMSET=name]` | `prj::regen_pkg ?simset?` | compile the VHDL packages of a simulation set, when a SystemVerilog testbench that imports one stops (see [Simulation](#systemverilog-testbenches-that-import-vhdl-packages)) |
| `make synth`, `bitstream`, `xsa` | `prj::build synth\|bitstream\|xsa` | build; outputs in `out/hw/` |
| `make update_xsa [FORCE=1]` | | deliver `out/hw/<project>.xsa` to the software: copy it into `sw/hw/`, committed (see [The hardware of the software](#the-hardware-of-the-software-swhw)) |
| `make release IP=name [VERSION=M.m]` | `prj::release name ?M.m?` | release an IP whose RTL is committed: package, commit `component.xml`, upgrade, export |
| `make check [WITH_EXPORT=1]` | `prj::check ?-with-export?` | checks before a commit; `WITH_EXPORT=1` also exports the project into `work/` and compares it with its snapshot, to find changes not exported (see [The project snapshot](#the-project-snapshot)) |
| `make diff` | | the files of the project changed after the last export, without Vivado: the diff in `work/project-changes.diff`, each file opened in VS Code with `code --diff` |
| `make hooks` | | make git run the checks of `hooks/` before every commit |
| `make clean`, `clean_force` | | delete everything generated |

Vivado and its tools run in `work/`, so that their scratch files (`.Xil/`, `NA/`, journals and logs) stay out of the product: relative paths typed in the Tcl console are relative to `work/`.

In a GUI not opened with `make vivado`, load the commands with:

```tcl
source <product>/hw/scripts/prj.tcl
prj::help
```

The same `source` loads the commands again in a GUI that is already open, after the scripts of `hw/scripts/` have changed (a new version of the template, a pull): the GUI reads them only when it opens the project, and would go on running the old ones.

## First time

1. Create the repository from the template, or copy-paste the files and initialize a git repository with:

   ```bash
   git init
   git add .
   git commit -m "Initial commit"
   ```

2. Edit `hw/project.tcl`: at least `project_name`, `part`, `board_part` and `ip_vendor`.
3. If the design uses licensed IPs outside the repository, copy `.env.example` to `.env` and set `VIVADO_IP_REPO_EXT`.
4. Create the project. This installs the git hooks, packages the local IPs, creates `hw/vivado/` and writes `hw/VIVADO_VERSION`:

   ```bash
   make project
   ```

   The targets that work on the project (`make vivado`, `export`, `synth`, `bitstream`, `xsa`) also create it first when `hw/vivado/` does not exist, so after a clone `make xsa` alone builds everything. An existing project is created again only when the snapshot has changed, see [After a pull](#after-a-pull-the-project-and-the-snapshot).

5. Open the GUI, create the block design and add sources. **Add files by reference from `hw/src/`, never with "Copy sources into project"**: copied files end up in `hw/vivado/` and are lost with it.

   ```bash
   make vivado
   ```

6. In the Tcl console, save the project and check it:

   ```tcl
   prj::export
   prj::check
   ```

7. Commit, including `hw/VIVADO_VERSION`, `hw/src/vivado_project.tcl` and the `component.xml` and `xgui/` of every local IP.

## The project snapshot

Whatever is done in the GUI is saved by `prj::export` into `hw/src/vivado_project.tcl`, written with `write_project_tcl`: files and their properties (VHDL-2008, libraries), simulation sets, run strategies, block designs. The GUI stays fully usable, and nothing needs to be written by hand.

`prj::export` also:

- moves catalog IPs created inside `hw/vivado/` (the GUI default location) to `hw/src/ip/<ip>/`, and uses the moved copy;
- validates every block design, and refuses to export when one is not valid: `write_project_tcl` writes `validate_bd_design` into the snapshot only for a block design that was validated, so without this step a block design changed in the GUI and saved without *Validate Design* would be created again without any check;
- leaves the IP repository of `.env` out of the snapshot, because its path depends on the machine;
- removes the header of `write_project_tcl` (date, paths of this machine) and turns the paths under `hw/` into `$origin_dir`. If an absolute path is still there, it refuses to write the snapshot;
- leaves out what is not a setting and would change the snapshot without any change to the project: the state of the runs (`needs_refresh`) and the usage counters of Vivado (`webtalk.*`, for example the number of simulations launched);
- warns (`template-prjutils-6`) about every `axi_interconnect` with a crossbar left on the default strategy (`STRATEGY 0`, *Custom*). With that strategy Vivado chooses the mode of the crossbar while it builds the block design, SASD (one transaction at a time, no IDs towards the slaves) or SAMD (several at a time, with IDs), and the snapshot saves only the strategy, not the mode: a project created again from it can get the other mode. With a slave that has no ID signals the validation of the block design then fails (`BD 41-237`, `ID_WIDTH`); with a slave that accepts both, the hardware changes without any error. The warning names the mode chosen now: to keep it, set the strategy of that interconnect in the GUI to *Minimize Area* (`STRATEGY 1`, SASD) or *Maximize Performance* (`STRATEGY 2`, SAMD), and export again. A project brought into the template from elsewhere is worth checking after its first creation: compare the modes with those of the original project.

`make project` recreates the project from the snapshot, then adds what the snapshot cannot know: the IP repository of `.env`, files added under `hw/src/` outside the GUI, and simulation sets for new IPs. The headers under `hw/src/sim/` (`.vh`, `.svh`) are not added to `sim_1`: a testbench finds them through its `` `include ``, relative to its own directory; a header that a simulation set needs in its file list is added to that set in the GUI, and the snapshot keeps it. Without a snapshot (the first time) it uses `hw/project.tcl` and the files under `hw/src/`.

After every change in the GUI:

```tcl
prj::export
prj::check
```

then commit. `make clean` refuses to delete a project whose block designs were saved after the last export.

A change made in the GUI and not exported would be missing from the commit, so the pre-commit hook compares the files of the project (the `.xpr`, the block designs and the other files of `*.srcs/`) with the copy taken at the last export, in `hw/vivado/.baseline/` (see [After a pull](#after-a-pull-the-project-and-the-snapshot)), and refuses the commit when they differ. A different file is not always a change: a build, from the GUI or from `make`, rewrites the `.xpr` by itself, adding a fileset and a run for every IP. Two commands tell the cases apart:

- `make diff` shows, without Vivado, which files changed and how: the diff goes into `work/project-changes.diff`, and each file opens side by side with its version of the last export in VS Code (`code --diff`), when `code` is found, as in the terminal of VS Code, also a remote one with Remote-SSH; otherwise it prints the commands. A diff made only of runs and filesets of IPs is a build.
- `make check WITH_EXPORT=1`, or `prj::check -with-export` in the Tcl console, exports the project into `work/` and compares it with its snapshot. This is exact, but it takes the time of an export. If they are the same the project has nothing to export: the check takes its current files as the new reference, and the commit goes through. If they differ it reports the changes, and `prj::export` saves them. Read the diff before exporting, also when nothing was changed by hand: the export writes into the snapshot whatever changed in the project, a wrong setting too.

The layout of the block designs, that is the positions of the blocks in the drawing, is left out of these comparisons and of those of `make sync`: the files in `bd/<name>/ui/` and the `regenerate_bd_layout` string of the snapshot. It is not hardware, and it changes without any change to the design: moving a block changes its coordinates, and the GUI writes the blocks in another order when it draws a block design. Moving blocks is therefore not a local change, and a project created again after a pull takes the layout of the snapshot. The snapshot itself keeps the layout as Vivado writes it.

### After a pull: the project and the snapshot

`hw/vivado/` is a local copy of the project, made from the snapshot. A pull, a checkout or an edit by hand can change the snapshot while the project stays as it was: the changes to the RTL arrive anyway, because the project points to the files in `hw/src/`, but the changes to block designs, filesets, simulation sets, properties and runs are only in the snapshot. To notice it, `prj::create` and `prj::export` keep two copies inside `hw/vivado/`, never committed:

- `.snapshot`, the snapshot the project matches: the one it was created from, or the one it wrote last;
- `.baseline/`, the files of the project at that moment that hold the choices made in the GUI: the `.xpr` (without its `WTX` usage counters), the `.bd` of each block design with its layout in `ui/`, and the other files of `*.srcs/`. The files that Vivado rewrites by itself are left out: the configuration of the IPs inside a block design (`bd/<name>/ip/`) and the `.bda`, both derived from the `.bd`, and the checkpoint of incremental synthesis.

`make vivado`, `synth`, `bitstream` and `xsa` run `make sync` (`prj::sync`) first, which goes through these steps:

1. **Has the snapshot changed?** The Makefile compares `hw/src/vivado_project.tcl` with `.snapshot` (a `cmp`, without Vivado). If they are the same, the project matches the snapshot and the command goes on: this is what happens almost always, and it costs nothing.
2. **Is the project open in a GUI?** If it is, the command stops: close the GUI first, because the project may have to be created again.
3. **Are the files of the project the same as in `.baseline/`?** If they are, nothing was changed since the project was created or exported: it is created again from the new snapshot and the command goes on. This check too is instant, and it covers a pull made without touching the project.
4. **Does the project, exported, give back its snapshot?** Different files are not yet a change: the first build rewrites the `.xpr` by itself, adding a fileset and a run for every IP and the strategy of each run, and a setting changed in the GUI lands among those same lines. So the project is exported into `work/local-export.tcl` and compared with `.snapshot`. This is exact, because the export of a project without changes gives back the snapshot it came from, but it takes the time of an export: a few minutes for a project with several block designs. It happens only when the snapshot has changed and the project was built or changed after its last export.
   - The same: no local changes, the project is created again from the new snapshot and the command goes on.
   - Different: the project has changes that were not exported, and the command stops. The message shows how to see them (`code --diff` of the two scripts, and the whole diff in `work/local-changes.diff`, with enough context to tell the block design or the run each line belongs to) and lists the three ways out below.

| Snapshot | Project | What happens |
|---|---|---|
| unchanged | anything | nothing, the command goes on |
| changed | open in a GUI | the command stops: close the GUI |
| changed | same files as `.baseline/` | created again from the new snapshot, at once |
| changed | files changed, but its export is the same as `.snapshot` | created again from the new snapshot, after the export used to compare |
| changed | its export differs from `.snapshot` | the command stops, with the diff and the three ways out |

With changes not exported the command stops, and the message lists three ways out:

1. go on with the local project as it is, without the new snapshot: `make <target> KEEP_LOCAL=1`. Vivado is not even started for the check, and the warning comes back at every command until one of the other two ways is taken;
2. write the local project over the new snapshot and merge the two versions with git: `make export FORCE=1` (see below);
3. discard the local changes and take the snapshot from git: `make <target> DISCARD_LOCAL=1` moves the whole project to `hw/vivado.bak/`, where it can still be opened, and creates it again. Only one copy is kept: the next one replaces it, and `make clean` leaves it alone. Like the whole check, `DISCARD_LOCAL=1` acts only when the snapshot has changed: to create again a project that matches its snapshot, `make clean_force`, then `make project`.

`make export` refuses as well when the snapshot changed, because it would replace it with the local project. The parameter that lets it go on says what is lost:

| The snapshot changed because | Overwriting it loses | Export with |
|---|---|---|
| a pull or a checkout brought a committed version | nothing: git keeps that version | `make export FORCE=1` |
| it has changes that are not committed (a merge in progress, an edit by hand) | those changes, for good | `make export DISCARD_LOCAL=1` |

The wrong one is refused, and the message names the right one. In the GUI the options are `prj::export -force` and `prj::export -discard-local`. `prj::ip` and `prj::release`, which end with an export, stop before doing anything.

After `make export FORCE=1` the snapshot holds the local project, and `git diff hw/src/vivado_project.tcl` compares it with the version that came with the pull. That is a two-way comparison: a line changed by the other side shows up as a line removed from the local version, and only memory tells the two apart. A three-way merge knows the common starting point too, the snapshot both versions came from, which is `hw/vivado/.snapshot` before the export: it merges by itself the changes that do not touch each other and leaves conflict markers only where both sides changed the same lines. It is done with git, before and after the export:

```bash
cp hw/vivado/.snapshot /tmp/base.tcl
make export FORCE=1
git show HEAD:hw/src/vivado_project.tcl > /tmp/theirs.tcl
git merge-file hw/src/vivado_project.tcl /tmp/base.tcl /tmp/theirs.tcl
```

Once the conflicts are solved and the snapshot committed, nothing else is needed: the export left the project with no local changes, so the next `make vivado` creates it again from the merged snapshot.

The usual way avoids all of this: export and commit before pulling, so that git merges the two snapshots and the project created again after the pull loses nothing.

**Looking at an old commit without touching the local project.** A `git checkout` of an old commit changes the snapshot too, so with changes not exported in the GUI the first `make vivado` stops with the three ways out, and none of them is meant for this: `KEEP_LOCAL=1` opens the local project with the RTL of the old commit, a mix of the two, and `DISCARD_LOCAL=1` moves it to `hw/vivado.bak/`, which keeps a single copy. The way to look at an old commit is a `git worktree`: a second directory of the same repository, with the old commit checked out and its own `hw/vivado/`. The main project stays as it is and no check fires:

```bash
git worktree add ../<name> <commit>
cd ../<name>
make vivado
```

and, when done, from the main directory:

```bash
git worktree remove ../<name>
```

The worktree shares the git hooks and the configuration of the `vitis-paths` filter with the main directory, and its checkout writes the paths of the worktree into the files of `sw/vitis/` (tested with classic Vitis 2021.2). Its `hw/vivado/` does not exist yet, so the first command creates the whole project from the snapshot of that commit: a minute for the example project, a few for a project with several block designs. The software part needs no build of the hardware, because `sw/hw/` holds the `.xsa` delivered at that commit. The alternative, without a second directory, is to save the local work before the checkout: export it and commit it, also on a working branch, or export it and put it aside with `git stash`.

A project created by an older version of the template has no copies to compare with: `make export` writes them, and until then the other targets stop as if it had changes. The GUI is recognized only when it was opened with `make vivado`, which passes the `.xpr` on its command line (found with `pgrep`, not available on Windows): a GUI opened by hand with *Open Project* is not seen, so open the project with `make vivado`.

## Build

From the Tcl console of the GUI:

```tcl
prj::build xsa
```

or from the shell, with the GUI closed:

```bash
make xsa
```

`synth` stops after synthesis, `bitstream` after `write_bitstream`, `xsa` also writes the hardware platform. Runs that are complete and up to date are not launched again. The outputs are `out/hw/<project>.bit` and `out/hw/<project>.xsa`, with the bitstream included in the `.xsa`.

### The hardware of the software: `sw/hw/`

`out/hw/` is generated and never committed, and `make xsa` rewrites its `.xsa` with new dates inside even when the hardware is the same. The software therefore does not read it: the Linux part (FSBL, device tree, `BOOT.bin`) and the Vitis workspace (platforms, `BOOT.bin` of Vitis Unified) take the hardware only from `sw/hw/<project>.xsa`, which is committed, and the bitstream from inside that `.xsa`, which holds it (it is a zip). FSBL, device tree, BSPs and bitstream always come from the same hardware, and a checkout of an old commit brings back the hardware of that commit without building it again.

The hardware is delivered to the software on purpose, when it is ready:

```bash
make xsa
make update_xsa
git add sw/hw
```

`make update_xsa` copies `out/hw/<project>.xsa` into `sw/hw/`, together with `<project>.usr_access`, the `USR_ACCESS` value of its bitstream (see the next section), that is the commit it was built from. It refuses an `.xsa` built from a `hw/` with changes that were not committed, because it would match no commit: commit them and run `make xsa` again, or deliver it anyway with `make update_xsa FORCE=1`. `make check` warns when the delivered `.xsa` is older than the last change to `hw/` (the scripts of the template left out) or was built from uncommitted changes. During development `make xsa` can run as often as needed: the software keeps using the delivered `.xsa`, and `git status` stays clean.

### Which build is on the board: USR_ACCESS

The bitstream carries the git commit of the product in `USR_ACCESS`, a 32-bit register of the 7-series configuration logic that `write_bitstream` sets without running synthesis or implementation again:

| Bits | Content |
|---|---|
| [31:4] | the first 7 hex digits of the commit (`git rev-parse --short=7 HEAD`) |
| [0] | dirty: `hw/` had changes that were not committed |

It is written by `hw/scripts/write_bitstream_pre.tcl`, which `prj::create` and `prj::build` set as the hook of `impl_1` that runs before `write_bitstream`, so it works also with *Generate Bitstream* in the GUI. Vivado does not know that a new commit changes the bitstream: when the implementation is up to date but the value differs from the one written last, `prj::build` runs only the `write_bitstream` step again. *Generate Bitstream* in the GUI does not: after a commit it says that the bitstream "has already completed and is up-to-date" and asks whether to run it again. Answer yes: it runs only `write_bitstream` again, and the bitstream gets the new commit (tested with Vivado 2021.2). Answering no keeps the bitstream of the old commit, which `prj::get_commit` then shows. A hook already set by the user is left alone, with a warning. To read it through JTAG, open the target in the Hardware Manager and run in the Tcl console:

```tcl
prj::get_commit
```

It prints the value, the commit and the dirty bit, and the subject of that commit with its distance from `HEAD`. The raw value is `get_property REGISTER.USR_ACCESS [current_hw_device]`.

From the logic it is read with the `USR_ACCESSE2` primitive, for example to show it in a register of an IP.

## Linux

The Linux part goes from `sw/hw/<project>.xsa`, the hardware delivered by `make update_xsa`, to the files of the SD card, without PetaLinux or Yocto. It runs on Linux hosts only (on Windows: WSL).

It needs, besides Vivado:

- Vitis of the same version (`bootgen`, and `xsct` or `sdtgen`, `lopper`, `vitis` depending on the version, see below), with its settings script sourced;
- a cross compiler (`arm-linux-gnueabihf-`), `cpp`, `dtc`;
- the host tools of the kernel and U-Boot builds: a host C compiler, GNU make, binutils, flex, bison, bc and the OpenSSL development headers, as listed in `Documentation/process/changes.rst` of the kernel sources;
- `wget` and `unzip` for the root filesystem and the bitstream inside the `.xsa`, `git`, and `fuser` and `pgrep` for the checks of open GUIs.

  On Fedora:

  ```bash
  sudo dnf install gcc make binutils flex bison bc openssl-devel dtc wget unzip git psmisc procps-ng
  ```

  On Debian and Ubuntu:

  ```bash
  sudo apt install build-essential flex bison bc libssl-dev device-tree-compiler wget unzip git psmisc procps
  ```
- checkouts of `linux-xlnx`, `u-boot-xlnx` and `device-tree-xlnx` at the tags of `sw/config.sh`. Their paths go in `.env` (see `.env.example`); `build.sh` checks the tags but never checks anything out.

Every choice of the Linux part is in `sw/config.sh`, committed with the product: tags of kernel, U-Boot and device-tree-xlnx, defconfigs, the board file of the device tree, cross compiler, load address, and the URL of the root filesystem (downloaded once into `out/sw/`).

Everything, from the `.xsa` to `out/sd-card/`:

```bash
make xsa
make linux_sd
```

`make linux_sd` runs, in order: `linux_fsbl`, `linux_uboot`, `linux_boot` (`BOOT.bin`), `linux_dtb`, `linux_kernel` and `linux_modules`, each also available on its own. The SD card gets `BOOT.bin`, `devicetree.dtb`, `uImage`, `uramdisk.image.gz` and the `.ko` of every `hw/ip/*/linux-driver/`.

- **Device tree**: generated from the `.xsa`, then `sw/dts/system-user.dtsi` is included at its end, to change the generated nodes through their labels (the instance names of the block design). The example sets the `compatible` of `example_ip_0` for its driver. `DT_BOARD` of `sw/config.sh` (`zedboard` in the template) selects the board file of the generator, which adds the devices of the board and gives the root of the tree the `compatible` with `xlnx,zynq-7000`. With the SDT backend it is required: without it the kernel does not recognise the Zynq and hangs after `Starting kernel ...`, printing nothing. For a board without a file, leave `DT_BOARD` empty and set the root `compatible` in `system-user.dtsi`.
- **Kernel options**: `CONFIG_...` lines in `sw/kernel/config.fragment` are merged into the configuration at every `make linux_kernel`.
- **Tags and Vivado version**: choose the tags of `sw/config.sh` for the Vivado version of the project before the first build of the Linux part. That build writes the version to `sw/VIVADO_VERSION` (commit it), and `build.sh` refuses to run when the project later moves to another version: choose the new tags, then delete `sw/VIVADO_VERSION`.
- **Backends for FSBL and device tree**, chosen by the Vivado version of the project:

  | Vivado | FSBL | Device tree |
  |---|---|---|
  | up to 2024.1 | xsct (`hsi`) | xsct with device-tree-xlnx (`DT_XLNX_SRC`, `DT_XLNX_TAG`) and the board file `DT_BOARD` |
  | from 2024.2 | Vitis Python API (`sw/scripts/fsbl-vitis.py`) | SDTGen with the board file `DT_BOARD`, then lopper for the tree seen by Linux |

  From 2024.2 xsct is deprecated, so it is not used even where it is still installed. Both backends are tested on the ZedBoard: xsct with 2021.2, SDT with 2025.1.
- **Root filesystem**: `uramdisk.image.gz` is downloaded once from `ROOTFS_URL` of `sw/config.sh` and kept in `out/sw/rootfs/`. When the server does not answer, `make linux_sd` stops after about a minute: copy the image by hand to `out/sw/rootfs/` (for example from another product) and run it again.
- **Kernel build directory**: `out/sw/linux`, or `LINUX_BUILD_DIR` in `.env`, for example to share one kernel build among products (a relative path starts from the root of the product).
- `make linux_clean` deletes `out/sw/` and `out/sd-card/`, so the kernel build too, unless `LINUX_BUILD_DIR` is outside `out/sw/`. `make clean` does not touch them, because the kernel build takes long.

On the board, after boot:

```bash
insmod example_ip.ko
cat /sys/bus/platform/devices/*.example_ip/version
```

## Bare-metal (Vitis)

A bare-metal part lives in the Vitis workspace `sw/vitis/`: platforms made from `sw/hw/<project>.xsa` (the hardware delivered by `make update_xsa`) and applications, created and edited in the Vitis GUI. Only what Vitis cannot recreate is committed (see `.gitignore`); the copy of the `.xsa` in the platforms, the sources, headers and libraries of the BSPs, `_ide/` and every build product are recreated.

The IDE follows the Vivado version of the project:

| Vivado | IDE | Committed | Repairs and build |
|---|---|---|---|
| up to 2023.1 | classic Vitis (Eclipse), tested with 2021.2 | `platform.spr`, `system.mss` of the BSPs, FSBL sources, project files and sources of applications and system projects | `sw/scripts/vitis-xsct.tcl`, with xsct |
| from 2023.2 | Vitis Unified, tested with 2025.1 | `vitis-comp.json` of every component, `bsp.yaml` and the CMake files of the BSPs with `hw_artifacts/`, FSBL sources, sources and CMake files of applications | `sw/scripts/vitis-unified.py`, with the Vitis Python API |

```bash
make vitis
make vitis_build
```

- `make vitis` opens the workspace in the Vitis GUI, started in `work/`. Before that it checks, in a fraction of a second, whether the workspace is out of date: projects not imported (classic Vitis, after a clone), a platform whose copy of the `.xsa` is missing or differs from `sw/hw/<project>.xsa` (after a clone or a new `make update_xsa`), BSPs without their sources. Only then it runs the Vitis tools to repair it: import the projects, update the hardware of the platform and delete `_ide/` of the applications (which would otherwise keep the old bitstream), regenerate the BSPs. It builds nothing: build in the GUI as usual.
- `make vitis_build` does the same repairs, then builds platforms and applications and checks that the files exist, without the GUI. With classic Vitis it builds the system projects too, which write `BOOT.BIN`; Vitis Unified has no system project, so `make vitis_build` writes `out/vitis/BOOT.bin` with `bootgen`: FSBL of the platform, the bitstream inside `sw/hw/<project>.xsa` and the application in `VITIS_BOOT_APP` of `sw/config.sh` (empty when there is only one).
- With classic Vitis the files are the same, byte for byte, as a build from the GUI (tested with 2021.2). Each application is built in its active configuration, chosen in the GUI (*Debug* or *Release*): Vitis keeps that choice in `.metadata/`, which is not committed, so after a clone it is *Debug*.
- **New hardware: always through the template.** When the `.xsa` of `sw/hw/` changes (after `make update_xsa`), the repair of `make vitis` and `make vitis_build` updates the hardware of each platform, regenerates **all** its BSPs, so that `xparameters.h` has the new addresses (a BSP that already has its sources would otherwise keep those of the old hardware), deletes `_ide/` of the applications, which would keep the old bitstream, and, with Vitis Unified, copies the new `ps7_init.c` and `ps7_init.h` into the sources of the FSBL (`zynq_fsbl/`), which `update_hw` leaves as they were: the FSBL would otherwise set up the PS of the old hardware, for example its old clocks. Classic Vitis rewrites them by itself. The FSBL sources are committed, so these two files change in git together with the hardware, and are committed with it.
- **Do not update the hardware from the Vitis GUI** (*Update Hardware Specification* in classic Vitis, *Switch XSA* in Vitis Unified): it skips those repairs. After each repair the scripts keep a copy of the `.xsa` they used, in `sw/vitis/.template-hw/` (not committed); if the hardware of a platform no longer matches it, the next `make vitis` or `make vitis_build` prints a warning and repairs the platform again with `sw/hw/<project>.xsa`, which is the hardware of the software in any case. Between an update in the GUI and that command, a build started in the GUI can mix old and new hardware: the `BOOT.bin` for the board is the one of `make vitis_build`, which always repairs first.
- The long output of the Vitis tools goes to `work/vitis.log`.
- **Warning, Vitis Unified: Clean loses the compiler options of the BSPs.** The options in `bsp.yaml` (for example `proc_extra_compiler_flags`, `-O2 -g ...` by default) reach the compiler only through *Regenerate BSP*, which configures the CMake build of the BSP with them; the build reuses that configuration and does not read `bsp.yaml`. *Clean* of the platform deletes the configuration, and the next build, from the GUI or from `make vitis_build`, creates it again without the options: the BSPs, and so the FSBL and the applications linked with `libxil.a`, are built without optimization and without debug information, with no message. After a *Clean* of the platform, run *Regenerate BSP* on its domains before building. `make vitis_build` only builds, like the GUI: it regenerates a BSP only when its sources are missing, as after a clone, and that regeneration applies `bsp.yaml`.
- Vitis writes the absolute path of the product into its project files: Vitis Unified into `bsp.yaml`, `app.yaml` and `vitis-comp.json`, again at every build; classic Vitis into `platform.spr` (the `.xsa` the platform was made from, from which it copies the hardware again in a clone), `.prj` and `.sprj`. A git filter (`hooks/vitis-paths.sh`, declared in `.gitattributes`) stores `@PRODUCT_ROOT@` in its place, so the files do not change from one clone to another and do not hold the home of whoever committed them. It also stores `config: None` for the `config: default` that *Regenerate BSP* writes into `bsp.yaml` (every build writes `None` again: both mean the default configuration), and `"mode":"gui"` for the `"mode":"cmd"` that xsct writes into `platform.spr` in place of the GUI. `hooks/install.sh` enables it in each clone, since git config is not part of the repository: run `make hooks` once after a clone (`make project`, and `make xsa` on a fresh clone, do it too). The pre-commit hook refuses a `.yaml` or `.json` with an absolute path of the machine, which is what a clone without the filter would commit.
- The `.cproject` and `.project` of classic Vitis are not filtered, because Vitis writes them without absolute paths. A directory added to them in the GUI is: an include directory outside the workspace chosen with *File system...*, for example headers made by another build of the product, is written as an absolute path, and the pre-commit hook refuses it. Write it relative to the workspace instead, with `${workspace_loc}`, for example `${workspace_loc}/../../out/<dir>` for `out/<dir>` of the product (`sw/vitis/` is two levels below the root).
- The GUI locks the workspace, so both refuse to start while it is open (they check its lock file with `fuser`). After a clone or a new `make xsa`: close the GUI, then `make vitis`.

## IPs

| IP | Where | How it reaches the project |
|---|---|---|
| Vivado catalog, in a block design | nowhere else: its configuration is in the snapshot | the block design |
| Vivado catalog, outside a block design | `hw/src/ip/<ip>/<ip>.xci` (moved there by `prj::export`) | added by reference, output products are ignored by git |
| Own, early development (stage A) | `hw/src/hdl/<ip>/`, testbenches in `sim/` | plain sources, or a module reference in the block design |
| Own, packaged in this project (stage B) | `hw/ip/<ip>/` | IP repository path |
| Released in its own repository (stage C), own or third party | `hw/ip_ext/<ip>/`, git submodule at a release tag | IP repository path |
| Licensed, cannot be committed | outside the repository, path in `.env` | IP repository path |

### Stage B: a local IP

```
hw/ip/my_ip/hdl/my_ip.v       top module named like the directory
hw/ip/my_ip/sim/my_ip_tb.sv   stops at the first failed assertion, prints TEST PASSED
```

Test the RTL, no packaging needed:

```tcl
prj::sim_ip my_ip
```

Package it, upgrade its instances and export the project:

```tcl
prj::ip my_ip
```

The first time `prj::ip` infers the package from the RTL, as the *Create and Package New IP* wizard does. The next times it keeps `component.xml` and merges the RTL changes, as *Re-Package IP* does, so customizations made with the GUI packager are kept: the two can be mixed. Every packaging increments `core_revision`. To also change the version (only `MAJOR.MINOR`, kept in `component.xml`):

```tcl
prj::ip my_ip 1.3
```

Commit RTL, `component.xml`, `xgui/` and `hw/src/vivado_project.tcl` together.

#### Releasing an IP

An IP with the hidden parameters of `example_ip` records in `component.xml`, and so in its registers, the commit of its RTL (`BUILD_ID`), whether the RTL had uncommitted changes (`BUILD_DIRTY`) and whether it is a development build (`VERSION_DEV`). The loop above packages while the RTL is not committed yet, so `component.xml` records the previous commit and dirty: that is fine during development, but not for a version to keep. Once the RTL is committed:

```bash
make release IP=my_ip
make release IP=my_ip VERSION=1.3
```

or `prj::release my_ip ?1.3?` in the Tcl console. It refuses when `hw/ip/my_ip/` has uncommitted changes or the new version is not greater; it packages the IP with `VERSION_DEV` 0, `BUILD_ID` the commit of the RTL and `BUILD_DIRTY` 0; it commits `component.xml` and `xgui/` of that IP only, with the message `feat(my_ip): release 1.3`; then, when the project exists, it upgrades the instances and exports the project, which is left to commit. No tag is created (the tags of the repository are the versions of the product), nothing is pushed.

`make check` lists the IPs that are not released or whose `component.xml` does not match their committed RTL.

### Stage C: an IP from another repository

```bash
git submodule add <url> hw/ip_ext/<ip>
git -C hw/ip_ext/<ip> checkout v1.2
git add hw/ip_ext/<ip>
git commit
```

## Simulation

There are two ways to simulate.

- `make sim` / `prj::sim` launches a simulation set of the project with Vivado, as *Run Simulation* does in the GUI, so it uses everything the simulation set holds: files, top, libraries, settings, block designs. Without an argument it simulates the active simulation set; `make sim SIMSET=<name>` or `prj::sim <name>` another one. It runs for the time set in the simulation set, and in batch it fails when Vivado stops or the log has a fatal error or an error; a testbench that prints `TEST PASSED` says so in the result. It needs the project, so `make sim` brings it in step with the snapshot first, as the build targets do.
- `make sim GUI=1` opens the GUI on the project and simulates there, with the waves. If the GUI is already open on the project the command stops: run `prj::sim` in its Tcl console, or *Run Simulation*.
- The simulation set to simulate becomes the active one first, because Vivado takes some of its settings, such as the include directories and the run time, from the active simulation set and not from the one it launches: without it, a simulation set could run for the default 1000 ns and end "without errors" before its tests. In batch the previous active simulation set comes back at the end, so the project does not change; with `GUI=1`, or from the Tcl console of the GUI, the simulated one stays active, as when it is chosen by hand.
- Before launching, `make sim` generates the simulation products of the catalog IPs that are not inside a block design (their `.xci` in `hw/src/ip/`, used by the RTL or by a module reference): a project created from the snapshot has none, and Vivado does not make them when it launches a simulation, so the simulation would run without the models of those IPs, with only a warning (`SIM-utils-52`). The products are made once, and the next simulations find them up to date. *Run Simulation* in the GUI does not do this: after the project is created again, simulate once with `prj::sim` or generate the output products of those IPs.
- When a simulation stops because something "is not declared", as when a SystemVerilog testbench imports a VHDL package that is not compiled yet, `make sim` compiles the VHDL packages with `prj::regen_pkg` and launches the simulation once more (see [SystemVerilog testbenches that import VHDL packages](#systemverilog-testbenches-that-import-vhdl-packages)).
- `make sim_all` / `prj::sim_all` simulates every simulation set of the project in one session of Vivado, in alphabetical order and each as `make sim` does, and writes into `out/sim_all/` (or `RESULTS=<dir>`, emptied first) the `simulate.log` of each set as `<set>.log` and a `summary.txt` with one line per set: `PASSED` (the testbench printed `TEST PASSED`), `FAILED` (with the first fatal error or error), `FINISHED` (no error and no `TEST PASSED`), `DID NOT RUN` (with the error of Vivado) or `SKIPPED`, for a set without files of its own, such as an empty `sim_1`, which has no testbench and would only run the top of the design without stimulus. It goes on after a set that fails and fails at the end if any did. Nothing in these files depends on the date or the machine, so two runs, before and after a change or in two clones, are compared with `diff -r`. When `sim_result_lines` of `hw/project.tcl` is set to a regular expression that matches the lines the testbenches print for each test, for example `{^(Note: )?Test|: (OK|FAILED)}` for `Test #1: OK` of a SystemVerilog testbench and `Note: Test 1 OK` of a VHDL `report`, each set also gets `<set>.txt` with only the lines of its log that match: a comparison test by test.
- `make sim_ip` / `prj::sim_ip` compiles the RTL of each IP and its `sim/` with `xvlog`/`xvhdl`, elaborates `<ip>_tb` and runs it, without the project and without Vivado: it works right after a clone. `IP=<name>` for one IP. The testbench stops at the first failed assertion and prints `TEST PASSED` at the end. It compiles the Verilog and SystemVerilog files before the VHDL ones, and the VHDL files in alphabetical order (see [Known issues](#known-issues)).
- `make project` creates a simulation set `sim_<ip>` for every IP with testbenches, with only that IP and its testbenches, running until `$finish`: `make sim SIMSET=sim_<ip>` runs in Vivado the same testbench as `make sim_ip IP=<ip>`.

### Block designs used only in simulation

A block design that only a testbench uses (a test bench of AXI peripherals, for example) is kept in the snapshot like any other, with its HDL wrapper, as long as the wrapper is made by Vivado: in the GUI, right-click on the block design, *Create HDL Wrapper*, then *Let Vivado manage wrapper and auto-update*. `write_project_tcl` then writes, after the block design, the commands that make the wrapper again with `make_wrapper` and add it to the right fileset, as it does for the top block design. Two ways work, both tested with Vivado 2021.2 by creating the project again from the snapshot:

- the block design created directly in a simulation set (*Create Block Design*, *Specify source set*: `sim_1` or another simulation set): its wrapper goes into that simulation set;
- the block design created in *Design Sources* and then set to simulation only, with its wrapper (*Source File Properties*, *Used in*): the wrapper goes into `sources_1` and keeps *Used in* simulation only.

A wrapper added by hand as a file is not supported: see [Known issues](#known-issues).

### SystemVerilog testbenches that import VHDL packages

xsim lets a SystemVerilog testbench import a VHDL package (`import types_pkg::*;`), but the `compile.sh` that Vivado writes for a simulation set runs `xvlog` on all the Verilog and SystemVerilog files first and `xvhdl` on the VHDL files after: the compile order sorts the files only within each language, and no setting changes that. When the library of the simulation is empty, `xvlog` does not find the package and the simulation stops with `'types_pkg' is not declared`. That happens at the first run of a simulation set, after *Reset Simulation* and after the project is created again (`make project`, `make sync`). It works again only once `xvhdl` has put the package into `xsim.dir/`, because the compilation is incremental, which is why commenting the `import` out, simulating once and putting it back seemed to help.

`prj::regen_pkg` compiles with `xvhdl` only the VHDL packages of a simulation set, in the compile order of Vivado and in the same directory and library the simulation uses (`<project>.sim/<simset>/behav/xsim/`). The packages of the IPs, generated inside `hw/vivado/`, are left out: they belong to libraries already compiled in the Vivado installation. When a simulation stops with that error, in the Tcl console:

```tcl
prj::regen_pkg
```

then launch the simulation again; `make sim` and `make sim_all` do it by themselves when the compilation says that something is not declared, so the command is needed mostly before *Run Simulation* in the GUI. Without an argument it uses the active simulation set; `prj::regen_pkg <simset>` takes another one. From the shell, with the GUI closed:

```bash
make regen_pkg SIMSET=<simset>
```

## Rules of the product: `local.mk`

The `Makefile` belongs to the template: a product that changes it loses the change, or gets a conflict, every time it takes a new version of the template. What a product needs in addition goes into `local.mk`, in the root of the product, which the `Makefile` reads at its end if it exists. `local.mk` belongs to the product: it is committed, and the template never ships or changes it.

It is the place for steps that the targets of the template must run first, because make lets a file add prerequisites to a target without touching its recipe. For example, a product whose testbenches include headers made by another build (programs compiled for a processor in the design) runs that build before every simulation:

```make
sim: test-programs

test-programs:
	make -C sw/tests sim
```

With this `local.mk`, `make sim` runs `make -C sw/tests sim` first, then the simulation; `make help` and the other targets are unchanged. New targets of the product (for example `test-programs` here) can be run on their own too.

Rules for `local.mk`:

- add prerequisites or new targets, never a recipe for a target of the template: make would use the last recipe it reads, with a warning (`overriding recipe for target`), and the target would no longer do what the README says;
- it is read at the end of the `Makefile`, so that `make` with no target still shows the help: a rule read earlier would become the default goal;
- local settings of one machine (paths, licensed IP repositories) go into `.env`, which is not committed; `local.mk` holds what is the same for everyone working on the product.

Files that a testbench includes and that another build makes outside `hw/src/` (the headers of the example above) must exist before the project is created, not only before the simulation. When Vivado creates the project and a header is missing, it cannot analyze the testbench that includes it, marks the testbench `AutoDisabled` and chooses another top for its simulation set (`TopAutoSet` in the `.xpr`), with no error: the simulation set then runs another testbench, or none (found in a product whose headers are deleted by `make clean_force`). The build of those files therefore goes before every target that can create the project, not only before `make sim`:

```make
sim project sync: test-programs
```

## Git hooks

The checks are in `hooks/vivado_consistency.pre_commit`. `make project`, or later:

```bash
make hooks
```

makes the `pre-commit` hook of git run that file. Nothing is copied: the hook calls the file of the repository, so a change to the checks applies at the next commit, without installing again. If the repository already has a `pre-commit` hook written in shell, the call is added at its beginning, with a warning; a hook in another language is left alone, and `make hooks` prints the line to add by hand.

The checks need no Vivado and refuse the commit when:

- a staged file contains an absolute path of this machine;
- a block design was saved after the last export;
- the files of the project differ from their copy taken at the last export (see [The project snapshot](#the-project-snapshot): after a build, `make check WITH_EXPORT=1` lets the commit through when nothing is missing from the snapshot);
- the RTL of a local IP is staged without its `component.xml`, that is, the IP was not packaged again;
- a submodule in `hw/ip_ext/` is not initialized, not on a release tag, has local changes, or is not at the commit being recorded;
- `VIVADO_IP_REPO_EXT` in `.env` is not a directory.

The hook reads only the files of the commit, and only for absolute paths. A wider report, which blocks nothing, reads every file that git does not ignore and also finds relative paths that point outside the product (`$origin_dir/../..` in the snapshot, `${workspace_loc}/../../..` of Vitis, or a path between quotes that starts with `../`), accepting those under the directories of `.env`:

```bash
make check_paths
```

In an HDL source a path between quotes is also tried from the directory where xsim runs a simulation set (`hw/vivado/<project>.sim/<set>/behav/xsim/`), because a file that a testbench opens while it simulates is found from there. It needs Python 3, and prints the time it took. It recognizes paths by their form, so it is a help, not a proof.

To commit anyway, once:

```bash
git commit --no-verify
```

The hook assumes that the product is the root of the git repository.

## The example

`hw/ip/example_ip/` is an AXI4-Lite peripheral (stage B) with three registers:

| Offset | Register | Access | Content |
|---|---|---|---|
| 0x0 | `VERSION` | RO | [31:24] major, [23:16] minor, [1] RTL not committed, [0] development build |
| 0x4 | `BUILD_ID` | RO | git hash of the last commit that touched `hdl/` |
| 0x8 | `SCRATCH` | RW | free register, to test bus access |

Version and build ID are hidden IP parameters written at every packaging. The driver reads them to tell which hardware it is talking to.

There is no block design: drawing one (Zynq PS7 plus `example_ip` on `M_AXI_GP0`) and exporting it is the first exercise. For a real project, delete `hw/ip/example_ip/` before the first `make project`.

`hw/project.tcl` sets the ZedBoard board part (`digilentinc.com:zedboard:part0:1.1`, from the Digilent board files), so that *Run Block Automation* configures DDR, MIO and clocks of the PS for the board. For another board, or without board files, change it or leave it empty; the installed board parts are listed in the Tcl console by:

```tcl
get_board_parts
```

Like part and top, the board part is read only when the project is created the first time: afterwards change it in the GUI (*Settings* → *General* → *Project device*) and export.

Changing the board does not reconfigure a processing system already in the block design: apply its preset too (double click on the PS, *Presets*, the board), or in the Tcl console:

```tcl
set_property -dict [list CONFIG.preset {ZedBoard}] [get_bd_cells processing_system7_0]
```

Without it the PS keeps UART, SD and DDR of the default configuration: the board does not boot and prints nothing. `make linux_fsbl` warns when no UART of the PS is enabled in the `.xsa`.

## Vivado versions

The template works with any Vivado from `vivado_min` (in `hw/project.tcl`) on. Nothing in it depends on a specific version: IP packages and the project snapshot are written by the Vivado you use. The version that runs `make project` the first time is written to `hw/VIVADO_VERSION`, and from then on every command refuses to run with a different one.

Migrating a project to another version is a deliberate step:

1. Create a branch, and make sure `hw/vivado/` exists, created by the **old** Vivado.
2. Delete `hw/VIVADO_VERSION`.
3. Open the project with the **new** Vivado, which upgrades it, then use *Report IP Status* to upgrade the IPs, and save:

   ```bash
   make vivado
   ```

4. Export: the snapshot is now written by the new version.

   ```tcl
   prj::export
   ```

5. Recreate the project from the new snapshot. This proves that it is complete, and pins the new version:

   ```bash
   make clean
   make project
   ```

6. Rebuild, compare the reports with the old version, and commit the new `hw/VIVADO_VERSION` together with the new snapshot.
7. With a Linux part: choose the tags of `sw/config.sh` for the new version, delete `sw/VIVADO_VERSION`, rebuild with `make linux_sd` and commit the new `sw/VIVADO_VERSION`.

## Known issues

Limits of the template and of Vivado that are known, with what to do. Each one is explained where it belongs.

| Issue | What happens | What to do |
|---|---|---|
| HDL wrapper of a block design added by hand, as a file, instead of with *Create HDL Wrapper* | `write_project_tcl` imports the generated file from `hw/vivado/` instead of making it again, and `prj::export` refuses the snapshot ("refers to a file inside vivado/") | remove the file from the project, then *Create HDL Wrapper* with *Let Vivado manage wrapper and auto-update* ([Block designs used only in simulation](#block-designs-used-only-in-simulation)) |
| `axi_interconnect` with a crossbar left on `STRATEGY 0` | the mode of the crossbar is chosen by Vivado and not saved: a project created again can get the other one (warning `template-prjutils-6` at export) | set the strategy in the GUI ([The project snapshot](#the-project-snapshot)) |
| Vivado GUI opened by hand with *Open Project* | `make sync` and `make sim GUI=1` do not see it, and could create the project again under it | open the project with `make vivado` ([After a pull](#after-a-pull-the-project-and-the-snapshot)) |
| Hardware updated from the Vitis GUI (*Update Hardware Specification*, *Switch XSA*) | BSPs and FSBL may keep the old hardware until the next `make vitis` or `make vitis_build` | update the hardware only with `make update_xsa`, then `make vitis` ([Bare-metal](#bare-metal-vitis)) |
| *Clean* of a platform in Vitis Unified | the BSPs are built without the compiler options of `bsp.yaml` | *Regenerate BSP* after a *Clean* ([Bare-metal](#bare-metal-vitis)) |
| SystemVerilog testbench importing a VHDL package, in a simulation set | the simulation stops with `'<package>' is not declared` when its library is empty | `make sim` and `make sim_all` compile the packages and launch again by themselves; with *Run Simulation* in the GUI, `prj::regen_pkg` first ([SystemVerilog testbenches that import VHDL packages](#systemverilog-testbenches-that-import-vhdl-packages)) |
| `make sim_ip` with VHDL packages | the Verilog files are compiled before the VHDL ones, and the VHDL files in alphabetical order: a package used by a SystemVerilog testbench, or named after the file that uses it, is not found | simulate through the simulation set `sim_<ip>` with `make sim` |
| *Generate Bitstream* in the GUI after a commit | Vivado says the bitstream is up to date, because the commit is not one of its inputs; kept as it is, the bitstream carries the old commit in `USR_ACCESS` | answer yes to *Re-run anyway*, which runs only `write_bitstream`, or use `make bitstream` / `prj::build bitstream` ([USR_ACCESS](#which-build-is-on-the-board-usr_access)) |
| Product in a path with spaces | the `Makefile` stops at once | move the product to a path without spaces ([Requirements](#requirements)) |

## Windows

**Windows is not tested**: the template was written to run on Windows too, but it has only been used on Linux, and some scripts rely on Linux tools (`pgrep`, `fuser`) that MSYS2 may lack or provide differently. What follows is the intended setup, not a tested one.

Run make from an MSYS2 shell: it provides both make and the bash that runs the recipes and the hooks. A standalone `make.exe` running recipes in `cmd.exe` is not supported.

```bash
pacman -S make
```

- Source Vivado's `settings64.bat` in the environment MSYS2 starts from, or add the Vivado `bin/` directory to the PATH.
- bash does not find `vivado.bat` as `vivado`: set `VIVADO_BIN=vivado.bat` in `.env` (to be verified).
- Keep the product in a short path: IP output products create very deep directories, and Windows limits path length.

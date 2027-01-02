# Contributing

Thanks for contributing! These are the rules for this repository. Read the general rules first; the sections after them are specific to this repository.

Contents: [Issues](#issues) · [Bug, feature or task?](#bug-feature-or-task) · [Labels](#labels) · [Commits](#commits) · [Pull requests](#pull-requests) · [Versions](#versions) · [Areas](#areas) · [Branches](#branches) · [RTL](#rtl-fpga-design) · [Firmware](#firmware) · [Software](#software)

---

## Issues

- **Search first.** Comment on an existing issue instead of opening a duplicate.
- **One problem per issue.** Two bugs are two issues, even if they were found together.
- **Use a template** when one fits (blank issues are allowed) and delete the sections that do not apply.
- **Title**: keep the prefix the template puts in (`bug(rtl): `, `feat: `, `task: ` ...). For a bug, describe the problem, not the solution: `bug(rtl): timer capture one tick late`. For a feature or a task, say what to do: `task: update the CI to the new toolchain`.
- **Be reproducible.** Versions (Vivado, kernel, commit of the bitstream), commands, measurements and logs are worth more than long descriptions.
- Security problems are **not** reported in public issues: contact the maintainer privately (the email on the GitHub profile).

## Bug, feature or task?

| Kind | Definition | Quick test | Examples |
|---|---|---|---|
| **Bug** | Something that is supposed to work, according to the spec, the docs or common sense, and does not. | "Is the current behavior wrong?" | Wrong value in a status register; driver fails to probe; timing not met |
| **Feature** | A new capability, or a change in what the product does, that a user or another system would notice. | "Would someone outside the code notice the difference?" | A new register in an IP; a new interrupt; a new option of the driver |
| **Task** | Work that has to be done but does not change what the product does. | Neither of the above | Refactoring; CI setup; dependency updates; documentation; board bring-up; a new version of the template |

When in doubt between feature and task: would the change appear under "New" in the release notes? If it would, it is a feature.

## Labels

| Tier | Labels | Used for |
|---|---|---|
| base | `bug`, `enhancement`, `task`, `documentation`, `testing`, `question`, `duplicate`, `invalid`, `wontfix`, `on develop` | Kind of issue, resolution, and `on develop` = closing commit is on `develop`, the issue closes when `develop` is merged into `main` |
| area | `area: rtl`, `area: fw`, `area: sw` | Which part of the product is involved, see [Areas](#areas) |
| advanced | `needs triage`, `breaking change`, `dependencies`, `do not close` | Triage, breaking changes, Dependabot, and `do not close` = referenced by a fix but not actually solved |

Label pull requests too: release notes are grouped by the labels of the merged pull requests.

## Commits

Commit messages follow the [Conventional Commits cheat sheet by qoomon](https://gist.github.com/qoomon/5dfcdf8eec66a051ecd85625518cfd13). Read it for the details; in short:

```text
<type>(<optional scope>): <description>

<optional body>

<optional footer>
```

| Type | When |
|---|---|
| `feat` | Add, change or remove a feature |
| `fix` | Fix a bug |
| `refactor` | Restructure without changing behavior (`perf` if it is for performance) |
| `style` | Formatting only |
| `test` | Add or fix tests |
| `docs` | Documentation only |
| `build` | Build system, toolchain, dependencies, version bumps |
| `ops` | CI/CD, deployment, infrastructure |
| `chore` | Anything else (`.gitignore`, waveform configurations `.wcfg`, housekeeping) |

- Description: imperative, lowercase, no final period: `fix(rtl/timer): correct the capture`.
- Scope is optional: put it when it helps to read the history, leave it out when it adds nothing. When present, it is the area the commit touches, from the table in [Areas](#areas), optionally followed by a part of it after a `/`: `rtl`, `rtl/<ip>`, `fw/<app>`, `sw/driver`. A commit that touches several areas, or none in particular (README, `.gitignore`), has no scope. Never an issue number: issues are linked in the footer.
- Breaking change: `!` before the colon (`feat(rtl)!: ...`) and a `BREAKING CHANGE:` footer if the description is not enough.
- One kind of file per commit: documentation (README, CONTRIBUTING), configuration files (`.gitignore`, the settings of the tools) and sources go in separate commits, even when they belong to the same change, so that each one can be reviewed and reverted on its own.

**Exceptions**: the first commit may be `Initial commit` (GitHub's default). Merge and revert commits keep the messages git creates (`Merge branch '...'`, `Revert "..."`). The commits made by the scripts of the template keep their own message: `make release` commits `feat(<ip>): release <M.m>`.

**Linking issues** (in the footer or in the pull request description):

| Write | Effect |
|---|---|
| `Fixes #12` / `Closes #12` / `Resolves #12` | Closes #12 when the commit reaches the default branch. On `develop` it adds `on develop`. |
| `Refs #12` | Links #12 without closing it. **Use this for partial fixes.** |
| `Fixes owner/repo#12` | Same as `Fixes`, for an issue in another repository |
| `Fixes #12, fixes #13` | Every reference needs its own keyword: `Fixes #12, #13` closes only #12 |

If an issue was referenced with `Fixes` by mistake, add `do not close` so automations ignore it, and reopen it if GitHub closes it.

## Pull requests

- Use the template: purpose, linked issues, overview, review guide, how it was tested. Keep only the checklist sections that apply.
- Title in the commit format, as the message the pull request would have if it were a single commit: `fix(sw/driver): handle a missing interrupt`. The type says what the change is, not the kind of issue: a bug is `fix`, a feature is `feat`, a task takes the type of its work (`build`, `test`, `docs`, `refactor`, `chore`, or `feat` when it adds something to the product).
- One topic per pull request; open it as a **draft** to get early feedback.
- Prefer a **merge commit** over squash, so that `Fixes #N` in the commits reaches the default branch. If you squash, keep the `Fixes #N` lines in the squash message.

## Versions

Releases use [Semantic Versioning](https://semver.org/): `vMAJOR.MINOR.PATCH`. The tags of the repository are the versions of the product, that is of the bitstream and the software released together; the IPs have their own versions (see [RTL](#rtl-fpga-design)).

| Bump | When | Commit type |
|---|---|---|
| **MAJOR** | You break compatibility with whoever uses it | `!` / `BREAKING CHANGE` |
| **MINOR** | You add something without breaking anything | `feat` |
| **PATCH** | You fix something without adding or breaking | `fix` (and everything else) |

- **`0.y.z` = initial development**: anything may change, and a breaking change only bumps MINOR. Go to `1.0.0` when it is used for real (firmware in the field, a validated board, an IP integrated in another design).
- **Pre-releases**: `v1.2.0-rc.1` for a candidate that still has to be validated.

### What "breaking compatibility" means depends on the public interface:

| Domain | Public interface | MAJOR | MINOR | PATCH |
|---|---|---|---|---|
| Software | API, CLI, file formats, configuration, device tree bindings | Remove or change functions, options, formats | New functions or options | Bug fixes |
| Firmware | External protocols, stored configuration format, supported hardware versions | Incompatible message change, configuration must be redone, hardware dropped | New messages or commands, new hardware supported | Bug fixes, optimizations |
| RTL (IP) | Ports, parameters, register map, bus protocol, guaranteed latency | Ports or parameters removed or renamed, incompatible register map, different latency | New optional ports or parameters with defaults, new registers | Bug fixes, timing or area improvements without behavior changes |

## Areas

The product has three areas, one label each. The scope of a commit names the area, and a part of it after a `/` when that helps: `rtl/<ip>`, `sw/driver`.

| Area | Label | Scope | Files |
|---|---|---|---|
| RTL | `area: rtl` | `rtl`, `rtl/<ip>` | `hw/src/` (RTL, constraints, testbenches, catalog IPs, the snapshot `vivado_project.tcl`), `hw/ip/` (local IPs), `hw/ip_ext/` (submodules of external IPs), `hw/project.tcl`, `hw/VIVADO_VERSION` |
| Firmware | `area: fw` | `fw`, `fw/<app>` | `sw/vitis/`: the bare-metal applications and their platform |
| Software | `area: sw` | `sw`, `sw/driver`, `sw/app`, `sw/dts`, `sw/kernel` | The Linux part in `sw/` (`config.sh`, `dts/`, `kernel/`, `VIVADO_VERSION`), the Linux drivers of the IPs in `hw/ip/<ip>/linux-driver/` (in `sw/drivers/<ip>/` for an IP that is not packaged), the Linux applications in `sw/apps/<app>/` (sources in `src/`, headers in `include/`, a `Makefile` that builds into the `out/` of the application, copied to the SD card by `make linux_sd`), and the scripts of the product |

Some files sit between two areas:

- **`sw/hw/`** holds the hardware delivered to the software by `make update_xsa`: the `.xsa` and the commit of the bitstream it contains (`.usr_access`). It belongs to the software, because it is what the software is built against: update it in its own commit, `build(sw): update the hardware to <short commit>`, after the RTL change it comes from is committed.
- **A Linux driver** lives next to its IP, in `hw/ip/<ip>/linux-driver/` (in `sw/drivers/<ip>/` while the IP is not packaged, built by a rule in `local.mk`), but it is software: its commits use `sw/driver` and the label `area: sw`. A change to the register map touches both: commit the RTL and the driver separately, and link both to the same issue.
- **The template** owns the `Makefile`, `hw/scripts/`, `hooks/` and `sw/scripts/`. Do not change them in the product: a change would be lost, or would conflict, at the next update of the template. The rules of the product go into `local.mk` (see the README); a fix to the template goes to the template repository, and reaches the product with the next update.

## Branches

**Initial development**: until the first release there is no `develop` branch. Every branch starts from `main` and is merged into `main` through a pull request, never by a direct push, and the issue closes when its pull request is merged.

At the first release `develop` is created from `main`, and from then on the rules below apply: this repository keeps a `develop` branch for integration; `main` holds released versions.

| Branch | Purpose | From | Merged into |
|---|---|---|---|
| `main` | Released versions, default branch. No direct pushes. | - | - |
| `develop` | Finished work waiting for the next release. Changes only through pull requests. | `main` | `main` at release |
| `feature/<issue>-<slug>` | A feature | `develop` | `develop` |
| `fix/<issue>-<slug>` | A bug fix | `develop` | `develop` |
| `task/<issue>-<slug>` | A task (refactor, docs, CI ...) | `develop` | `develop` |
| `hotfix/<issue>-<slug>` | Urgent fix to a released version | `main` | `main`, then `main` into `develop` |

- Branch names are lowercase with `-`. Branches linked to an issue start with its number: `fix/42-uart-overrun`. Other branches use a short name that says what they do: `task/ci-setup`.
- Pull requests target `develop`; only hotfixes target `main`.
- When the closing commit of an issue reaches `develop`, the issue gets the `on develop` label; it is closed when `develop` is merged into `main`.
- A release is a merge of `develop` into `main` (merge commit, not squash), followed by a tag `vX.Y.Z` on `main` and a GitHub Release with generated notes.

## RTL (FPGA design)

- **Export before committing.** A change made in the GUI is saved only by `prj::export` into `hw/src/vivado_project.tcl`. The pre-commit hook (`make hooks`) refuses a commit when the project differs from the last export; do not skip it with `--no-verify` to commit a change to the design.
- **The snapshot goes with its sources, in one commit.** When `hw/src/vivado_project.tcl` changes, the commit takes the whole snapshot and every changed file of the project: RTL, IPs, constraints, testbenches, waveform configurations, and the shaders the testbenches include. Do not split the snapshot into parts, and do not commit it apart from its sources: each commit must rebuild a project that matches its files. Only files outside the project, such as documentation, go in commits of their own.
- Simulation must pass (`make sim`, or `prj::sim_all` in the Tcl console); add or update a testbench for every behavioral change. If the repository has a lint configured (Verilator `--lint-only`, Vivado methodology checks ...), it must be clean too.
- Timing must be met for the documented target and clock; report WNS and utilization in the pull request.
- Commit only what cannot be regenerated: RTL, constraints, testbenches, IP packages and the snapshot `hw/src/vivado_project.tcl`. `hw/vivado/`, `work/` and `out/` are generated, and are never committed.
- The only file made by the tools that is committed is the `.xsa` in `sw/hw/` (see [Areas](#areas)). The software is built from it, so whoever works only on the software does not have to run synthesis and implementation, and the checkout of an old commit gives hardware and software that match. `make update_xsa` refuses an `.xsa` built from uncommitted changes, and `make check` warns when the delivered `.xsa` is older than the last change to `hw/`.
- `hw/VIVADO_VERSION` is the Vivado version of the product. Change it only when the port of the product to a new Vivado version is finished and tested, in a commit of its own.
- **Version of an IP**: expose it in the design (a `VERSION` parameter in a package, and a read-only version register if the IP has a register map), so software can check it. Vivado imposes a two-number version (`M.m`, in `component.xml`): MAJOR and MINOR keep the meaning of [Versions](#versions), and the core revision, which Vivado increments at every packaging, takes the place of PATCH. Release an IP with `make release IP=<ip>` once its RTL is committed.

  | Bump | When | Example |
  |---|---|---|
  | **MAJOR** | A port is removed or renamed, a register moves, latency changes | `1.2` -> `2.0` |
  | **MINOR** | A new optional port or parameter with a default, a new register | `1.2` -> `1.3` |
  | **Core revision** | A bug fix, or better timing or area with identical behavior | `1.2` stays `1.2`, the core revision goes from 4 to 5 |

- `USR_ACCESS` identifies the build of the whole bitstream (the commit it was made from), not the version of an IP: the two are different and both are kept.

## Firmware

- The build of every application must pass. If the repository has a CI, check its result: a failure that the change did not cause (a broken runner, a tool that changed) does not block the pull request, but say so in it.
- In the pull request, state the board you tested on and the bitstream it ran (the commit in `sw/hw/<project>.usr_access`).
- Pin and peripheral assignments live in one place (`hw/src/constr/*.xdc` for the pins, the block design for the addresses) and the firmware takes them from the `.xsa` (`xparameters.h`), never as numbers written by hand.
- Never commit secrets or credentials (Wi-Fi passwords, keys, tokens).
- **Version**: keep it in one place (e.g. `version.h`) and make it readable at runtime (boot log, a version command or message), so a device in the field can tell which firmware it runs. Examples:
  - `v1.3.0 -> v2.0.0`: a message on an external interface changes its layout, so the other side must be updated too.
  - `v1.3.0 -> v1.4.0`: a new command or message; support for a new version of the hardware.
  - `v1.3.0 -> v1.3.1`: a bug fix with no change to the protocol.

## Software

- If the repository has a formatter or a linter, they must pass. Without them, `shellcheck` for shell scripts and `scripts/checkpatch.pl` for kernel code are suggested. If the repository has a CI, check its result: a failure that the change did not cause does not block the pull request, but say so in it.
- New behavior comes with tests when the project has a test suite.
- Document user-visible changes (README, `--help`, docs).
- Never commit secrets, credentials or personal data.
- The versions of the Linux part (kernel and U-Boot tags, defconfigs, rootfs) are in `sw/config.sh`: change them in a commit of their own, `build(sw): ...`, after booting the board with them.
- A driver checks the version register of its IP at probe, and refuses an IP whose MAJOR it does not support, as the driver of `example_ip` does.
- **Version**: the public interface is what users and other programs rely on: API, CLI options, file formats, configuration, device tree bindings. The version of the product is the tag of the repository (see [Versions](#versions)); a driver or a library released on its own keeps its version in one place (`MODULE_VERSION`, `CMakeLists.txt` ...) and bumps it in the release commit: `build(release): bump version to 1.4.0`.

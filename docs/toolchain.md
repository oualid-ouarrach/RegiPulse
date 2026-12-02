# Reproducing verification

The verified environment is x86-64 Debian 13. The flow uses open-source tools
and Python's standard library. Install Git, Bash, curl, CA certificates, Make,
G++, Perl, Python 3, util-linux and `libreadline8t64` through the system package
manager. The simulator installer checks package SHA-256 values before extracting
them to a user-owned directory.

| Tool | Validated version | Use |
| --- | --- | --- |
| Verilator | Debian 5.048-1 | Lint, timed simulation, SVA, UVM and RTL code coverage |
| Icarus Verilog | Debian 12.0-2+b1 | Independent four-state procedural RTL simulations |
| Accellera UVM | 2020.3.1, commit `78c06547a2a0a29b3dc9dcafae62b75b2ff61544` | UVM smoke and advanced testbench |
| OSS CAD Suite | Linux x86-64, 2026-11-23 | Yosys, SymbiYosys, ABC, Bitwuzla and Z3 |

Download the Linux x86-64 archive from the [OSS CAD Suite 2026-11-23 release](https://github.com/YosysHQ/oss-cad-suite-build/releases/tag/2026-11-23).
The archive SHA-256 is `c01d93f2f9091ba7eeb18540334fa0aaefa843b343cbdd627fd7669391de47ba`.
From the repository root, place the suite in `.toolchain/oss-cad-suite`.

```sh
./scripts/install_simulators.sh
tar -xzf /path/to/oss-cad-suite-linux-x64-20261123.tgz -C .toolchain
export PATH="$PWD/.toolchain/bin:$PWD/.toolchain/oss-cad-suite/bin:$PATH"
```

Z3 must be on `PATH` for Verilator's constrained randomization. The UVM runner
checks out the pinned source, or accepts an Accellera source tree through
`UVM_HOME`. The build uses `UVM_NO_DPI`. The installed Verilator 5.048 emits
`COVERIGN` for the class-based covergroups, bin definitions and crosses needed
here. The functional collector uses checked transaction observations.
The RTL coverage build enables native line, branch and toggle counters.

## Run checks

```sh
make check
make test-iverilog
make uvm
make structural
make waves
make regression
make coverage
make uvm-negative
make formal
```

| Entry point | Scope | Evidence under `BUILD_DIR` |
| --- | --- | --- |
| `make check` and `make test-iverilog` | Lint, component and integration benches. Bound SVA runs with Verilator. | Component and directed simulation logs |
| `make uvm` | Phase 1 APB and SPI UVM smoke | `uvm/` |
| `make structural` and `make waves` | Yosys structural elaboration and waveform rendering | Structural logs and `waves/` |
| `make regression` | Quick advanced regression, seeds 101–102 per wrapper | `regression/` |
| `make coverage` | Full advanced regression, seeds 101–120 per wrapper, and coverage gate | `coverage/` |
| `make uvm-negative` | Scoreboard mismatch and first-frame MISO faults, seed 105 per wrapper | `negative/` |
| `make formal` | Complete formal task set | `formal/` |
| `make verification-quick` | Phase 1 checks, quick UVM and coverage, fault experiments and quick formal | Same locations |
| `make verification-full` | Phase 1 checks, full UVM and coverage, fault experiments and all formal tasks | Same locations |

Rerun a seed or select a shorter formal or coverage profile.

```sh
make regression REGRESSION_OPTIONS='--interface axil --seed 107'
make coverage REGRESSION_OPTIONS='--profile quick'
make formal FORMAL_ARGS=--quick
make formal FORMAL_ARGS='--task fifo_depth3_cover'
```

`BUILD_DIR` defaults to `build`. Use a fresh directory when switching
tool versions. `JOBS` sets C++ build and formal concurrency.
`REGRESSION_JOBS` sets simulation concurrency and `REGRESSION_TIMEOUT`
sets the per-seed wall limit in seconds. The advanced testbench also has a
100 ms simulation watchdog. `VERILATOR`, `IVERILOG`, `VVP`, `PYTHON`,
`YOSYS` and `SBY` override tool commands. Each regression invocation
writes fresh per-run logs and updates the JSON and Markdown summaries.

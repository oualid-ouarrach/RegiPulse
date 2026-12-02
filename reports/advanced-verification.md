# RegiPulse advanced digital verification

## Implementation

The milestone builds on `91800dd52ee48aac770db674fa701b4ae34b301e`,
confirmed as the configured repository's `main` tip. The initial working tree
was clean and Git integrity checks passed.

| Files | Contribution |
| --- | --- |
| `verification/uvm/rp_apb_if.sv` and `rp_apb_pkg.sv` | Extended APB4 agent, active/passive configuration, reset-aware driver, sequences and setup/access monitoring |
| `verification/uvm/rp_axil_if.sv` and `rp_axil_pkg.sv` | AXI4-Lite agent with independent AW/W/AR scheduling, B/R backpressure, concurrent traffic, monitor and reset cancellation |
| `verification/uvm/rp_spi_if.sv` and `rp_spi_pkg.sv` | Reactive SPI slave, independent pin sampling, phase/order/width framing, timing and cancellation checks |
| `verification/uvm/rp_model_pkg.sv` | Reference queues, software access and IRQ model, cycle-ordered bus and SPI scoreboard |
| `verification/uvm/rp_control_if.sv`, `rp_env_pkg.sv`, `rp_scenarios_pkg.sv` and `rp_advanced_top.sv` | Shared environment, virtual sequences, directed corner cases and verification-only fault controls |
| `verification/uvm/rtl_coverage.vlt`, `scripts/run_uvm.sh`, `scripts/regression.py` and `Makefile` | Simulator build, timeouts, per-seed logging, fail status and coverage collection |
| `formal/*.sby`, `formal/*_formal.sv` and `scripts/run_formal.py` | Reproducible formal harnesses, task runner and preserved proof evidence |
| `.github/workflows/rtl.yml`, `README.md`, `docs/` and `reports/` | Local and CI entry points, traceability, results and reproduction guide |

The scoreboard derives AXI4-Lite request service order from accepted pin
handshakes and the documented arbitration rule. It compares bus responses
and IRQ against independently modeled software state. The SPI monitor
reconstructs MOSI and MISO and times physical edges. The scoreboard checks
serial results against accepted START commands and staged slave data. The
queue model applies RX completion after any same-edge software pop and
retains hardware events when an IRQ clear coincides with a new event.

RTL corrections required in this milestone **0**.

## Execution

| Tool | Version |
| --- | --- |
| GNU Make | 4.4.1 |
| GNU C++ | 14.2.0 |
| Python | 3.12.14 |
| Verilator | 5.048, Debian 5.048-1 |
| Icarus Verilog | 12.0, Debian 12.0-2+b1 |
| Accellera UVM | 2020.3.1, `78c06547a2a0a29b3dc9dcafae62b75b2ff61544` |
| Z3 | 4.15.5, used by Verilator constrained randomization |
| Yosys | 0.71+77, `11d972c20` |
| SymbiYosys | v0.71-7-gb21f778 |
| ABC / Bitwuzla / Yices | 1.01 / 0.9.1 / 2.8.0 |
| actionlint | 1.7.12 |

| Command | Observed result |
| --- | --- |
| `make check` | PASS. Both wrappers linted. FIFO depths 1, 3 and 255 and 10 component SPI frames passed. All 13 directed integration scenarios passed with bound SVA. |
| `make test-iverilog` | PASS. Component and directed integration benches passed in the procedural four-state flow. |
| `make uvm` | PASS. APB4 smoke checked 13 transfers and one SPI frame, with zero UVM errors and fatals. |
| `make structural` | PASS. Yosys reported zero structural problems for either wrapper. |
| `make waves` | PASS. Directed simulation generated the VCD and waveform SVGs. |
| `make regression` | PASS. Seeds 101 and 102 passed on both wrappers. |
| `make coverage` | PASS. Full seeded regression plus functional and native code coverage collection. |
| `make uvm-negative REGRESSION_JOBS=1` | PASS. The runner verified all four intentional simulator failures. |
| `make formal` | PASS. All 19 formal tasks passed. |
| `make formal FORMAL_ARGS=--quick BUILD_DIR=build/formal-ci` | PASS. All 12 selected CI tasks passed. |
| `actionlint .github/workflows/rtl.yml` | PASS. The quick coverage and formal profiles were exercised locally. Remote workflow executions for this change **0**. |

## Full seeded regression

Executed seeds for each wrapper were `101, 102, 103, 104, 105, 106, 107, 108,
109, 110, 111, 112, 113, 114, 115, 116, 117, 118, 119, 120`.
All 40 completed with native exit 0 and zero UVM errors or fatals.

| Interface | Passed | Bus transfers | Reads | Writes | Expected error responses | Completed SPI frames |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| APB4 | 20/20 | 24,529 | 8,248 | 16,281 | 3,566 | 2,263 |
| AXI4-Lite | 20/20 | 25,787 | 9,399 | 16,388 | 4,177 | 2,258 |

| Seed | APB4 transfers | APB4 SPI frames | AXI4-Lite transfers | AXI4-Lite SPI frames |
| ---: | ---: | ---: | ---: | ---: |
| 101 | 1230 | 114 | 1287 | 114 |
| 102 | 1227 | 117 | 1285 | 114 |
| 103 | 1234 | 112 | 1304 | 114 |
| 104 | 1232 | 114 | 1304 | 114 |
| 105 | 1222 | 115 | 1285 | 114 |
| 106 | 1224 | 112 | 1294 | 112 |
| 107 | 1222 | 115 | 1290 | 114 |
| 108 | 1218 | 115 | 1293 | 112 |
| 109 | 1225 | 111 | 1285 | 113 |
| 110 | 1229 | 112 | 1288 | 112 |
| 111 | 1223 | 113 | 1281 | 115 |
| 112 | 1233 | 110 | 1282 | 113 |
| 113 | 1229 | 112 | 1287 | 113 |
| 114 | 1224 | 113 | 1288 | 112 |
| 115 | 1225 | 113 | 1291 | 112 |
| 116 | 1222 | 112 | 1297 | 112 |
| 117 | 1229 | 113 | 1293 | 110 |
| 118 | 1229 | 114 | 1282 | 112 |
| 119 | 1225 | 112 | 1287 | 112 |
| 120 | 1227 | 114 | 1284 | 114 |

The regression runner records each command, timeout, exit status and
severity count in `build/coverage/summary.json`. Each attempt has its own
log and the collector accepts coverage only from successful completions.

### Expected failures and recovery

| Interface | Fault | Seed | Native exit | UVM errors | UVM fatals | Bus transfers | Completed SPI frames |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| APB4 | Scoreboard | 105 | 1 | 1 | 0 | 1,222 | 115 |
| APB4 | MISO | 105 | 1 | 2 | 0 | 1,222 | 115 |
| AXI4-Lite | Scoreboard | 105 | 1 | 1 | 0 | 1,285 | 114 |
| AXI4-Lite | MISO | 105 | 1 | 2 | 0 | 1,285 | 114 |

The forced scoreboard error changes one expected read. The MISO fault
inverts the first physical frame at the testbench-to-DUT input. The checker
detects the resulting RXDATA mismatch and verifies a later clean RXDATA
read after the injector stops. The directed suite also exercises recovery
after command errors, FIFO boundaries, stalled responses and interrupted
SPI frames.

The first fault-run parser rejected the detections because Verilator padded
the bus name with whitespace. The rerun used whitespace-aware matching
and checked the exact expected UVM severity counts.

## Coverage

Transaction-based functional coverage reached **226/226 (100.00%)** against the 95% target.
Native class covergroups with named bins and crosses produced `COVERIGN` on
Verilator 5.048. The collector defines its denominator in
`scripts/regression.py` and saves observations and exclusions in
`build/coverage/functional-coverage.json`.

| Cross | Covered | Reachable |
| --- | ---: | ---: |
| SPI mode × bit order × frame-length class | 40 | 40 |
| SPI mode × divider class | 12 | 12 |
| Bus interface × access outcome | 16 | 16 |
| Queue × FIFO state × operation | 21 | 21 |
| Interrupt source × mask state | 16 | 16 |
| Reset × outstanding SPI and bus state | 4 | 4 |

The uncovered functional bin list is empty.
The denominator includes all 32 widths, all 16 strobes, four chip selects
and the supported AXI4-Lite channel combinations for this setup. The single
register port precludes a simultaneous TX enqueue and START. A full queue
can accept a push alongside a successful pop. Only DONE and RX_OVERFLOW
originate independently of the register port and can coincide with W1C.

| Native RTL code coverage | Hit | Instrumented | Coverage |
| --- | ---: | ---: | ---: |
| Line | 38 | 39 | 97.44% |
| Branch | 104 | 104 | 100.00% |
| Toggle | 3,294 | 3,338 | 98.68% |

The SPI engine's default state-recovery case at `rtl/rp_spi_engine.sv:133`
was the unhit line point. The SPI safety proof checks legal states from
sampled reset. Upper-address alias tests increased toggle coverage from
94.79% to 98.68%. Of the 44 unhit toggle points, 26 are from address bit 1,
8 from the response low bit, 8 from upper chip-select index bits in the
four-select configuration, and 2 from the tied-high APB ready signal.
The register proof checks full-width decode and alignment. The native
database and per-file counts are part of the saved run. Verilator may
combine identically parameterized instances or omit optimized signals.

## Formal results

The full suite passed eight unbounded safety tasks, two bounded model
checks and nine reachability tasks. The run recorded 123 passing assertions
in the safety tasks, 41 in BMC and 73 reached cover goals. Solver versions,
task configurations, proof bounds and assumptions are in the [formal report](formal.md).
The generated `build/formal/results.json` records each assertion and cover
result. The logs and VCD witnesses preserve reachability evidence. The
full run produced zero FAIL, UNKNOWN or timeout tasks and zero remaining
counterexamples.

## Scope and delivery

- Advanced simulation uses a 12-bit address, depth-three FIFOs and four chip selects. The independent directed and formal suites cover additional FIFO depths.
- The advanced simulation is two-state. It observes cycle-level SPI behavior and bus pins. Board timing and asynchronous glitches are outside that measurement.
- Formal endpoints and fairness apply to the stated models and configurations. SPI completion progress is bounded to 1–4 bits and divider 0–3. AXI4-Lite progress is conditional on bounded channel arrival and response stalls.
- Fault experiments exercise the checker and the serial input path. Production sequential-state upset injection was outside the executed fault set.
- Future milestones cover the embedded driver, gate-level and DFT verification, physical implementation, and release review.

Suggested commit groups are UVM agents and model, scenarios and regression
with coverage, formal properties and runner, then CI and documentation.
The [toolchain guide](../docs/toolchain.md) lists setup, one-seed reruns and
quick and full commands. The review package contains a Git patch against
`91800dd` and the actual run evidence. Apply the patch with `git apply`
after checking it against a clean baseline using `git apply --check`.

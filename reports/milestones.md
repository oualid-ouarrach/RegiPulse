# Milestone tracker

## Phase 1 · RTL foundation

The validated baseline is commit `91800dd`. A fresh Cloud run reproduced
lint, directed RTL simulation with Verilator and Icarus,
the APB4 UVM smoke, Yosys structural checks and waveform generation.

The directed integration bench passes 13 scenarios with 12 bound
assertions on Verilator. The component benches check FIFO depths 1, 3 and
255 and 10 SPI frames, including the maximum divider. The smoke checks
13 APB4 transfers and one full-duplex SPI frame.

## Combined Phase 2 and 3 · Advanced digital verification

| Area | Verification |
| --- | --- |
| UVM | Shared APB4 and AXI4-Lite environment, reactive SPI slave, pin monitor and transaction scoreboard |
| Regression | 20 independent seeds per wrapper, with transaction counts and per-seed logs |
| Functional coverage | 226 of 226 defined reachable bins across the full regression |
| RTL code coverage | Native Verilator line, branch and toggle measurements |
| Fault detection and recovery | Deliberate scoreboard mismatch and first-frame MISO corruption on both wrappers |
| Formal | 19 passing tasks covering FIFO, SPI, register core, interrupts, APB4 and AXI4-Lite |
| CI | Workflow includes quick simulation, coverage and formal tasks with saved evidence |

The [engineering report](advanced-verification.md) records command and
test results. The [formal report](formal.md) documents proof methods,
bounds, assumptions and reachability. The [verification plan](../docs/verification-plan.md)
and [requirements matrix](../docs/traceability.md) describe the checks.

## Remaining milestones

| Milestone | Pending work |
| --- | --- |
| Software integration | Portable C driver, unit tests, RTL co-simulation and a sensor example |
| Synthesis and DFT | Technology mapping, gate-level simulation, educational scan and scan-mode tests |
| Physical implementation | SKY130 floorplan, routing, timing and physical checks, plus measured power, performance and area |
| Release | Release-candidate regression, reproducibility review and versioned publication |

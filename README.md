# RegiPulse

**ASIC IP Design and Pre-Silicon Verification**

RegiPulse is a configurable SPI master peripheral for SoC integration, developed in SystemVerilog. It supports APB4 and AXI4-Lite through two wrappers that share the same SPI core and register map.

## Architecture

![RegiPulse architecture](assets/architecture.svg)

- Full-duplex SPI with all four modes (0–3).
- Configurable frame size (1–32 bits) and MSB-first or LSB-first transmission.
- Programmable clock divider and 1–16 chip selects.
- Independent 32-bit TX and RX FIFOs, configurable from 1 to 255 words.
- Interrupts for transfer completion, FIFO errors, invalid accesses and aborts.
- Zero-wait-state APB4 and AXI4-Lite with independent channels and backpressure support.

The [register map](docs/register-map.md) and [design specification](docs/specification.md) describe the software interface and peripheral behavior.

## Verification

The verification environment combines directed RTL tests, SystemVerilog Assertions, UVM constrained-random tests and formal verification.

- APB4, AXI4-Lite and SPI UVM agents with an independent reference model and scoreboard.
- Directed tests for FIFO boundaries, interrupts, SPI modes, reset and abort.
- Multi-seed regression, functional coverage, RTL code coverage and fault injection.
- Formal safety and reachability checks, with bounded progress checks.

### Verification results

| Check | Result |
| --- | ---: |
| Directed integration scenarios | 13/13 passed |
| UVM regression | 40/40 seeds passed |
| Bus transactions | 50,316 |
| Completed SPI frames | 4,521 |
| Functional coverage | 226/226 bins (100%) |
| RTL line coverage | 97.44% |
| RTL branch coverage | 100% |
| RTL toggle coverage | 98.68% |
| Fault-injection checks | 4/4 detected |
| Formal verification | 19/19 tasks passed |
| Yosys structural checks | 0 problems reported |

These are recorded development results. Functional coverage is measured against the defined transaction-based bins; formal results apply to the documented configurations and assumptions.

See the [advanced verification report](reports/advanced-verification.md) and [formal verification report](reports/formal.md) for details.

### Simulation waveforms

**SPI modes 0–3**

![SPI timing](assets/spi-modes.svg)

**FIFO and interrupt behavior**

![FIFO and interrupt behavior](assets/fifo-interrupt.svg)

## Run the tests

The validated environment is Debian 13 with open-source tools: Verilator, Icarus Verilog, Accellera UVM, Yosys and SymbiYosys. Follow the [toolchain setup](docs/toolchain.md), then run:

```sh
make check
make test-iverilog
make uvm
make structural
make regression
make coverage
make uvm-negative
make formal
```

Logs and generated results are saved under `build/`.

## Project structure

```text
rtl/                Synthesizable SystemVerilog design
assertions/         SystemVerilog Assertions
tests/              Directed testbenches
verification/uvm/   UVM agents, model and scenarios
formal/             Formal properties and proof tasks
scripts/            Build and verification scripts
docs/               Technical documentation
reports/            Verification results
assets/             Architecture and timing diagrams
```

## Next steps

- Embedded C driver and RTL co-simulation.
- Technology mapping, gate-level simulation and scan testing.
- SKY130 physical implementation, timing, power and area analysis.

## License

Apache License 2.0. See [LICENSE](LICENSE).

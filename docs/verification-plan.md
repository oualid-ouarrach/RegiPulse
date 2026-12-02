# Verification plan

The [specification](specification.md) and [register map](register-map.md)
define the expected behavior. The [traceability matrix](traceability.md)
maps requirements to checks. Execution and measurement evidence is in
the [advanced verification report](../reports/advanced-verification.md).

## Phase 1 checks

| Entry point | Scope and pass criterion |
| --- | --- |
| `make check` | Both wrappers lint, the component bench checks FIFO and SPI behavior, and the directed integration bench completes with bound SVA enabled. |
| `make test-iverilog` | The component and integration procedural checks pass in a second simulator. |
| `make uvm` | The standalone APB4 UVM smoke checks 13 bus transactions and one SPI frame with zero errors and fatals. |
| `make structural` | Yosys elaborates, lowers and checks both wrappers. |
| `make waves` | The directed run produces a VCD and the renderer generates the waveform figures. |

## Advanced UVM checks

The testbench selects either bus wrapper and shares one virtual sequence.
Configurable monitors check the pin protocols. The scoreboard uses queues
for modeled storage and schedules SPI retirement from the documented
half-period formula. It predicts register effects from external bus requests,
compares responses and IRQ, and checks observed serial frames against
expected payloads and timing. The slave drives independent MISO data.
The simulation configuration uses a twelve-bit address, four chip selects and
non-power-of-two FIFO depth three.

| Scenario | Required checks |
| --- | --- |
| `register_boundaries` and `random_register_traffic` | Reset values, rw/ro/wo permissions, offsets, all strobes, reserved bits and rejected commands. |
| `fifo_irq_pass` and `concurrent_completion` | FIFO saturation, depletion and wrap, ordered data, every interrupt with its mask enabled and disabled, W1C and same-edge hardware priority. |
| `random_frames` and `random_active_spi` | All 32 widths, modes, bit orders, chip selects, independent random TX/RX payloads, divider classes and software accesses during SPI. |
| `spi_recovery` | Abort and reset during setup, shifting and hold, followed by known-good traffic. |
| `bus_recovery` and concurrent AXI traffic | APB consecutive accesses, independent AW/W arrival, read/write arbitration, independent B/R backpressure and cancellation of captured transactions. |
| `make uvm-negative` | A deliberately wrong read expectation and a testbench MISO inversion each produce the expected checker diagnostic and a nonzero simulator exit. The MISO case checks a later successful RX read. |

A passing nominal seed requires a completed simulation, zero UVM errors
and fatals, and agreement between the completion marker and transaction
records. The full profile executes 20 seeds per wrapper. Seeds 101–104
distribute the long divider-65535 test across the four modes.

## Coverage criteria

`make coverage` checks at least 95% of reachable functional bins. The
collector defines bins explicitly and uses completed and checked transaction
records, including modeled events checked through register values and IRQ.
The JSON report lists uncovered bins and eligibility restrictions.

| Cross | Reachable combinations |
| --- | --- |
| SPI mode × bit order × width class | Four modes, two orders, five width classes |
| SPI mode × divider class | Four modes and three divider classes |
| Bus interface × access outcome | Both wrappers and eight outcomes |
| FIFO state × operation | Empty, interior and full for both queues and applicable operations |
| Interrupt source × mask | Eight sources with the mask enabled and disabled |
| Reset × transaction state | Idle, SPI, bus, and overlapping SPI plus bus |

All 32 widths, all 16 byte strobes, each configured chip select, bus spacing,
AXI channel ordering and stalls, and separate SPI cancel stages also have
bins. A single register port prevents simultaneous TX enqueue and START.
Only hardware-originated DONE and RX_OVERFLOW can coincide with a W1C
access. RX completion can coincide with a read even when the RX queue is
empty or full. These restrictions determine the denominator.

The native Verilator instrumented RTL line, branch and toggle totals are
reported separately from functional bins. The code report counts counter
hits at least once across passing seeds and aggregates by RTL source file.

## Formal checks

Dedicated harnesses observe production modules and state. The formal report
records each method, result and task bound. The harnesses establish relevant
reachability through cover witnesses, document reset and bus assumptions, and
bound selected progress scenarios explicitly. See the [formal verification
report](../reports/formal.md).

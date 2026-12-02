# Requirements traceability

The Phase 1 checks are in the [directed integration bench](../tests/tb_regipulse.sv),
[component bench](../tests/tb_components.sv) and [UVM smoke](../verification/uvm/rp_apb_smoke_pkg.sv).
Named assertions are [bound properties](../assertions/regipulse_properties.sv).
Advanced sequence names refer to the [shared virtual scenarios](../verification/uvm/rp_scenarios_pkg.sv).
Proof scope and execution results are in the [formal report](../reports/formal.md)
and [advanced verification report](../reports/advanced-verification.md).

| ID | Requirement | Phase 1 check | Advanced check |
| --- | --- | --- | --- |
| BUS-01 | APB4 completes in access with zero wait states and applies each request’s side effect once | `apb_register_access`, `rp_apb_smoke_test` | `bus_recovery`, APB monitor, `apb_prove` and `apb_cover` |
| BUS-02 | AXI4-Lite accepts AW and W independently and issues one response per pair | `axi_channels` | `bus_recovery`, AXI monitor, `axi_prove` |
| BUS-03 | AXI4-Lite holds B and R responses stable under backpressure and permits read and write progress independently | `axi_channels`, `hold_write_response`, `hold_read_response` | `bus_recovery`, AXI monitor, `axi_prove`, `axi_bmc` and `axi_cover` |
| BUS-04 | An AXI4-Lite read and a complete write share the register port without dropping either request | `axi_channels` | Contending read/write requests, scoreboard arbitration, `axi_prove` and `axi_cover` |
| BUS-05 | Wrappers produce their documented error response and expose the same register behavior | `apb_register_access`, `axi_channels`, `axi_spi` | Bus result cross, scoreboard responses, `apb_prove`, `axi_prove` and `register_prove` |
| REG-01 | Reset exposes default format, divider, empty FIFO status, cleared interrupts and fixed ID | `apb_register_access`, `apb_abort_reset`, `rp_apb_smoke_test`, `reset_state` | `reset_registers`, scoreboard, `register_prove` |
| REG-02 | Register direction, address alignment and full-width decode are enforced | `apb_register_access`, `axi_channels` | `register_boundaries`, high-address alias tests, `register_prove` |
| REG-03 | Byte strobes merge configuration and write zeroes into unstrobed TX lanes. Zero-strobe writes to writable registers are no-ops | `apb_register_access`, `axi_channels` | `register_boundaries`, all strobe patterns, `register_prove` |
| REG-04 | Illegal configuration and command encoding propagate errors without changing the active configuration | `apb_register_access` | `register_boundaries` and `random_register_traffic`, `register_prove` |
| REG-05 | Busy rejects incompatible commands and configuration writes, while TX enqueue and RX dequeue remain available | `apb_abort_reset` | `fifo_irq_pass` and `random_active_spi`, `register_prove` |
| REG-06 | TX and RX flush discard queued words individually while idle | `apb_fifo_irq` | `fifo_irq_pass`, `register_prove` and FIFO proof tasks |
| SPI-01 | Every CPOL and CPHA combination has the documented idle, launch and sample edges | `apb_mode0`, `apb_mode1`, `apb_mode2`, `apb_mode3`, `check_frame` | `random_frames`, SPI pin monitor, `spi_prove` |
| SPI-02 | Frame width and bit order select low-word bits, and received data is right-aligned | `apb_mode0`–`apb_mode3`, `check_frame` | All 32 widths, both bit orders, full-duplex scoreboard |
| SPI-03 | Divider controls every half-period and CS setup and hold timing | `apb_mode0`–`apb_mode3`, `check_frame` | All divider classes, SPI pin monitor, `spi_prove` and `spi_bmc` |
| SPI-04 | An accepted start consumes one queued TX word and selects exactly one valid active-low CS | `apb_fifo_irq`, `check_frame`, `start_requires_data`, `chip_select` | Scoreboard START, SPI pin monitor, `register_prove` and `spi_prove` |
| SPI-05 | Completion makes one RX result available when space exists, sets DONE, and releases busy | `apb_mode0`–`apb_mode3`, `axi_spi`, `rp_apb_smoke_test`, `completion_is_atomic` | `concurrent_completion`, `register_prove` and `spi_bmc` |
| FIFO-01 | FIFO words are returned in order, including after pointer wrap, and level and empty/full flags reflect occupancy | `apb_fifo_irq`, `rp_fifo_check` | `fifo_irq_pass`, reference queues and FIFO proof tasks |
| FIFO-02 | Depth 1, non-power-of-two depth 3 and maximum depth 255 operate correctly | `rp_fifo_check` | Depths 1, 3 and 8 in formal, depth 3 in UVM |
| FIFO-03 | Full simultaneous push and pop preserve count and return the old head. Empty simultaneous requests retain the incoming word | `rp_fifo_check` | FIFO prove and cover at depths 1, 3 and 8 |
| FIFO-04 | An RX completion at full preserves older words unless a simultaneous RX read frees a slot | `apb_fifo_irq`, `apb_rx_full_pop`, `receive_accept`, `receive_overflow` | `concurrent_completion`, `register_prove` and `register_cover` |
| FIFO-05 | An RX read at empty reports underflow and returns zero, including when a new word arrives on the same edge | `apb_fifo_irq`, `apb_rx_empty_pop` | `concurrent_completion`, `register_prove` and FIFO proof tasks |
| FIFO-06 | TX overflow and TX underflow report bus errors with the corresponding IRQ events | `apb_fifo_irq` | `fifo_irq_pass`, bus result cross and `register_prove` |
| IRQ-01 | Events are sticky while masked, enabled pending events assert the level-sensitive IRQ and W1C clears selected bits | `apb_fifo_irq`, `rp_apb_smoke_test`, `irq_mask` | `fifo_irq_pass`, per-cycle IRQ scoreboard, `irq_prove` and `irq_cover` |
| IRQ-02 | A new event wins over a same-cycle clear of its status bit | `apb_done_w1c`, `event_priority` | `concurrent_completion`, `irq_prove`, `irq_cover` and `register_cover` |
| IRQ-03 | RX overflow and DONE latch together on a dropped receive word | `apb_fifo_irq` | `fifo_irq_pass` and `concurrent_completion`, `register_prove` |
| IRQ-04 | Rejected accesses, command errors and accepted aborts set their distinct events | `apb_register_access`, `apb_abort_reset` | `fifo_irq_pass`, IRQ source/mask cross and `register_prove` |
| REC-01 | Abort restores idle serial pins, discards the active frame and permits a follow-up transfer | `apb_abort_reset`, `check_abort_and_reset`, `abort_stops_frame` | `spi_recovery`, `spi_prove` and `spi_cover` |
| REC-02 | Reset clears active SPI, pending interrupts and queue state, and permits a follow-up transfer | `apb_abort_reset`, `check_abort_and_reset` | `spi_recovery` and reset overlap, `spi_prove` and `register_cover` |
| REC-03 | Reset cancels pending AXI4-Lite captures and responses | `axi_reset`, `reset_channels` | `bus_recovery`, AXI reset channel bins, `axi_prove` and `axi_cover` |

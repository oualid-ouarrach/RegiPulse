# RegiPulse

RegiPulse is a configurable SystemVerilog SPI master for SoC integration.
The APB4 and AXI4-Lite wrappers share the same SPI core and register map.

![RegiPulse architecture](assets/architecture.svg)

- Full-duplex SPI in modes 0–3, with 1–32 bits per frame and either bit order.
- Programmable clock divider and 1–16 active-low chip selects.
- Independent 32-bit TX and RX FIFOs, each configurable from 1 to 255 words.
- Maskable interrupts for transfer completion, FIFO errors, invalid accesses and abort.
- Zero-wait APB4 and AXI4-Lite with independent read and write response channels.

One START command consumes one TX word. A completed frame queues the RX
word when space is available. Software can abort a frame and keep other
words queued. See the [specification](docs/specification.md) and
[register map](docs/register-map.md) for integration details.

## Verification

The directed benches run on Verilator and Icarus. The advanced UVM suite
uses APB4, AXI4-Lite and SPI agents, an independent register and FIFO model,
and a scoreboard. SymbiYosys checks selected safety, progress and
reachability properties.

```sh
make check
make test-iverilog
make uvm
make regression
make coverage
make formal
```

The [toolchain guide](docs/toolchain.md) describes setup, quick and full
targets, fault injection and individual-seed reruns. Reports and logs are
generated under `build/`. See the [advanced verification results](reports/advanced-verification.md)
and [formal scope](reports/formal.md) for measurements and assumptions.

### Simulation waveforms

![SPI modes 0 to 3](assets/spi-modes.svg)

![AXI4-Lite handshakes](assets/axil-handshake.svg)

![FIFO and interrupt behavior](assets/fifo-interrupt.svg)

## Source layout

| Directory | Contents |
| --- | --- |
| `rtl/` | Synthesizable wrappers and SPI core |
| `assertions/` and `tests/` | Bound assertions and directed testbenches |
| `verification/uvm/` | UVM agents, reference model and scenarios |
| `formal/` | SymbiYosys tasks and property harnesses |
| `docs/` and `reports/` | Design specifications and verification records |

## License

Apache License 2.0. See [LICENSE](LICENSE).

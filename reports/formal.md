# RegiPulse formal verification

Run `make formal` from the repository root with the OSS CAD Suite `bin`
directory on `PATH`. The suite requires SymbiYosys, Yosys with the Slang
frontend, ABC, Bitwuzla and Yices for ABC witness reconstruction. Run
`make formal FORMAL_ARGS=--quick` for the CI selection, or rerun a single task
with `make formal FORMAL_ARGS='--task fifo_depth3_cover'`.

The runner writes `build/formal/results.md` and `build/formal/results.json`
with the exact tool versions, methods, bounds, exit codes and individual
property outcomes. The accompanying task directories contain SBY logs and
witnesses. Each invocation uses a new directory and preserves prior logs
and witnesses.
A failure, timeout, unknown result or missing property report produces a
nonzero runner exit status.

## Method and assumptions

The harnesses instantiate the production RTL. Slang resolves hierarchical
observations of selected state and control signals in the formal harnesses.
There are no verification constructs in the production RTL. Each model
uses a single rising-edge clock. Reset is active low and sampled on that
edge. Every proof starts with a reset edge. Later reset edges remain free to
occur while requests, queue entries and frames are active. Inputs are
unconstrained except for the protocol rules and progress conditions below.

PDR and successful temporal induction establish unbounded safety for the
specific elaborated configuration. The induction depth bounds the search
for an inductive argument. BMC checks the assertion within a finite prefix
from reset. Cover mode searches for reachable witnesses within its bound.
The step numbers in the generated report are solver steps and include the
initial state and assertion sampling. Bitwuzla checks that the assumptions
are satisfiable before checking properties. The separate cover tasks exercise
meaningful antecedents and recovery paths.

| Scope | Configuration and properties | Additional assumptions and reachability |
| --- | --- | --- |
| FIFO | 32-bit data at depths 1, 3 and 8. Proves occupancy and pointer bounds, accepted operations, reset and flush, occupancy preservation on simultaneous accepted operations, wrap at the configured depth, and oldest-word data order against a separate shift-queue model. | Push, pop, clear and data are arbitrary after the initial reset. Covers empty and full simultaneous requests, rejected push and pop, both pointer wraps, flush when occupied and reset when occupied. At full, simultaneous push is legal only with an accepted pop. At empty, a push can be accepted alongside a rejected pop. |
| Interrupts | All eight event and enable bits. Proves the IRQ reduction, reset, W1C, unrelated bit retention and priority of concurrent hardware events. | Events, clear and enable writes are arbitrary. Covers masked pending state, unmasking pending events, clearing pending events, set versus clear and reset with pending state. |
| Register core | Twelve address bits, depth-three FIFOs and four chip selects. Proves direction permissions, errors and read payloads, byte-lane merge/zeroing, command constraints, TX and RX side effects, concurrent RX completion and pop, reset and interrupt update priorities. | A request represents one commit edge on the common register port. Request inputs and MISO may vary each cycle. Covers rejected operations, zero and partial strobes, RX dequeue, concurrent RX push and pop, hardware set versus clear and reset or abort in a frame. Autonomous receive and interrupt events can still occur during a rejected software request. |
| APB4 bridge | Twelve address bits. Proves that setup cannot issue a register request, a legal access issues one request, the data and strobes are routed correctly, and the core error is forwarded only on a completing access. | Selected access follows a selected setup with stable address and payload. Read strobes are zero. The core response inputs are arbitrary. Covers good and rejected reads, a partial write, adjacent transfers, reset during setup and error suppression outside access. Register-core response correctness is checked separately. |
| AXI4-Lite bridge | Twelve address bits and one outstanding slot per direction. Proves payload and response stability, ownership by accepted AW/W and AR tokens, buffered register requests, response codes, reset cancellation and opposite-last-grant arbitration. | The master holds valid and payload stable on stalled AW, W and AR. Core data and error are arbitrary. The deadline and cover tasks additionally assume the complementary write channel arrives within three edges of the first accepted half, and B/R are stalled at most three response clocks. The bounded deadlines are nine clocks from the first accepted write channel and six from accepted AR. Covers both deadlines, ordering, arbitration, independent stalls, errors and reset recovery. |
| SPI engine | Four chip selects. PDR covers all frame lengths, bit orders, modes and 16-bit dividers for state transitions, exclusive select, half-period timing, idle level, reset, abort and completion ownership. | The progress BMC assumes accepted starts select 1–4 bits and divider 0–3. Without reset or abort after an accepted start, completion is due after `(2 × frame bits + 1) × (divider + 1)` clocks. Covers interrupted shift and hold, active reset, invalid selection, normal completion and the 36-clock maximum of the restricted configuration. The standalone idle pin follows CPOL. The register-core harness checks low SCLK after reset with the default configuration. |

The results apply to the selected properties and configurations. Deeper
FIFOs, other address widths and chip-select counts, asynchronous clock
relationships and complete bus protocol compliance are outside the proof
scope. Simulation separately checks full-duplex payloads across all SPI
frame lengths and modes.

## Executed results

The full run used SymbiYosys v0.71-7, Yosys 0.71+77, ABC 1.01,
Bitwuzla 0.9.1 and Yices 2.8.0 for PDR witness reconstruction.
All 19 tasks passed. The selected CI profile passed all 12 tasks.

| Task | Configuration | Method | Engine | Depth | Checks passed | Result |
| --- | --- | --- | --- | ---: | ---: | --- |
| `apb_prove` | `formal/apb.sby` | PDR safety proof | `abc pdr` | — | 7/7 | PASS |
| `apb_cover` | `formal/apb.sby` | Bounded reachability | `smtbmc bitwuzla` | 12 | 6/6 | PASS |
| `axi_prove` | `formal/axi.sby` | PDR safety proof | `abc pdr` | — | 14/14 | PASS |
| `axi_bmc` | `formal/axi.sby` | Bounded model checking | `smtbmc bitwuzla` | 20 | 16/16 | PASS |
| `axi_cover` | `formal/axi.sby` | Bounded reachability | `smtbmc bitwuzla` | 16 | 17/17 | PASS |
| `fifo_depth1_prove` | `formal/fifo.sby` | k-induction safety proof | `smtbmc bitwuzla` | 6 | 12/12 | PASS |
| `fifo_depth1_cover` | `formal/fifo.sby` | Bounded reachability | `smtbmc bitwuzla` | 20 | 8/8 | PASS |
| `fifo_depth3_prove` | `formal/fifo.sby` | k-induction safety proof | `smtbmc bitwuzla` | 6 | 14/14 | PASS |
| `fifo_depth3_cover` | `formal/fifo.sby` | Bounded reachability | `smtbmc bitwuzla` | 20 | 8/8 | PASS |
| `fifo_depth8_prove` | `formal/fifo.sby` | k-induction safety proof | `smtbmc bitwuzla` | 6 | 19/19 | PASS |
| `fifo_depth8_cover` | `formal/fifo.sby` | Bounded reachability | `smtbmc bitwuzla` | 20 | 8/8 | PASS |
| `irq_prove` | `formal/irq.sby` | PDR safety proof | `abc pdr` | — | 6/6 | PASS |
| `irq_cover` | `formal/irq.sby` | Bounded reachability | `smtbmc bitwuzla` | 10 | 5/5 | PASS |
| `register_prove` | `formal/register.sby` | k-induction safety proof | `smtbmc bitwuzla` | 8 | 28/28 | PASS |
| `register_cover` | `formal/register.sby` | Bounded reachability | `smtbmc bitwuzla` | 32 | 10/10 | PASS |
| `spi_prove` | `formal/spi.sby` | PDR safety proof | `abc pdr` | — | 23/23 | PASS |
| `spi_bmc` | `formal/spi.sby` | Bounded model checking | `smtbmc bitwuzla` | 42 | 25/25 | PASS |
| `spi_cover` | `formal/spi.sby` | Bounded reachability | `smtbmc bitwuzla` | 16 | 5/5 | PASS |
| `spi_progress_cover` | `formal/spi.sby` | Bounded reachability | `smtbmc bitwuzla` | 42 | 6/6 | PASS |

The cover tasks reached all 73 goals. The deepest FIFO-wrap witness reached
step 11 at depth 8. The register-core concurrent receive read reached step 14.
The AXI write fairness boundary reached step 14 and the maximum reduced SPI
transfer reached step 39. The complete list of reached steps and witness paths
is in the generated report. Remaining counterexamples **0**.

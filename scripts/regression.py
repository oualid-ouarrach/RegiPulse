#!/usr/bin/env python3
"""Run RegiPulse UVM simulations and summarize monitored functional coverage."""

import argparse
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor
from itertools import product
import json
import math
from pathlib import Path
import re
import resource
import subprocess
import tempfile
import time


REPO = Path(__file__).resolve().parents[1]
BUSES = ("apb", "axil")
QUICK_SEEDS = (101, 102)
FULL_SEEDS = tuple(range(101, 121))
NEGATIVE_SEED = 105
RESULT = re.compile(r"^RP_RESULT (apb|axil) (\d+) (\d+) (\d+) (\d+) (\d+)$")
FAULTS = {"scoreboard": "+RP_FORCE_MISMATCH", "miso": "+RP_FORCE_MISO"}
INJECTIONS = {"RP_INJECT SCOREBOARD_MISMATCH": "scoreboard", "RP_INJECT MISO_FIRST_FRAME": "miso"}
SCOREBOARD_READ_ERROR = re.compile(
    r"^UVM_ERROR\b.*\[SCOREBOARD_BUS\]\s+(?:APB|AXI)\s+read\s+addr=([\da-f]+)\b", re.I
)

# Address names also make the uncovered bins readable without a register map.
REGISTER_NAMES = {
    0x00: "CTRL", 0x04: "DIV", 0x08: "CMD", 0x0C: "STATUS",
    0x10: "TXDATA", 0x14: "RXDATA", 0x18: "LEVEL", 0x1C: "IRQ_STATUS",
    0x20: "IRQ_ENABLE", 0x24: "ID",
}
READABLE = ("CTRL", "DIV", "STATUS", "RXDATA", "LEVEL", "IRQ_STATUS", "IRQ_ENABLE", "ID")
WRITABLE = ("CTRL", "DIV", "CMD", "TXDATA", "IRQ_STATUS", "IRQ_ENABLE")
OUTCOMES = (
    "ok", "alignment", "decode", "direction", "command", "tx_overflow",
    "tx_underflow", "rx_underflow",
)
IRQ_SOURCES = (
    "DONE", "TX_OVERFLOW", "TX_UNDERFLOW", "RX_OVERFLOW", "RX_UNDERFLOW",
    "ACCESS", "CMD_ERROR", "ABORTED",
)
WIDTH_CLASSES = ("1", "2-7", "8", "9-31", "32")
DIVIDER_CLASSES = ("minimum", "intermediate", "maximum")
FIFO_ORDINARY = (
    ("empty", "push"), ("interior", "push"), ("interior", "pop"), ("full", "pop"),
    ("full", "rejected_push"), ("empty", "rejected_pop"),
    ("empty", "flush"), ("interior", "flush"), ("full", "flush"),
)
FIFO_SIMULTANEOUS = (
    ("interior", "both"), ("full", "both"), ("empty", "push_and_rejected_pop"),
)
RESET_CONDITIONS = ("idle", "spi", "bus", "spi_bus")
RESET_SPI = ("spi_setup", "spi_shifting", "spi_hold")
RESET_AXI = ("axi_aw", "axi_w", "axi_ar", "axi_b", "axi_r")
ABORT_STAGES = ("setup", "shifting", "hold")
AXI_ORDERS = ("aw_first", "w_first", "same")
AXI_PRESSURE = ("none", "b_only", "r_only", "both")
AXI_GRANTS = ("read", "write")
APB_ACCESS = ("consecutive", "separated")
W1C_STATES = ("zero", "one", "coincident")

EXCLUSIONS = (
    "Only the four implemented chip selects of the simulation configuration are frame bins. "
    "Rejected chip-select encodings are command errors.",
    "Legal access bins follow the documented directions. Rejected directions use error bins.",
    "A single register port cannot accept a TX enqueue and a START on the same edge. "
    "RX completion is independent of the register port and can coincide with a read.",
    "An empty FIFO cannot accept a pop. An empty RX FIFO can retain a completion and reject the "
    "same-edge software pop. A full FIFO cannot accept a push without a pop.",
    "Only DONE and RX_OVERFLOW can occur independently of the register port on a W1C edge. "
    "The other event sources consume that port.",
    "AXI ordering, response backpressure, arbitration and captured channels apply only to AXI4-Lite. "
    "APB4 has no stored address or response channels.",
)


def reachable_bins():
    modes = range(4)
    orders = ("msb", "lsb")
    write_ops = ("write-full", "write-partial", "write-zero")
    return {
        "spi_mode": set(product(modes)),
        "spi_order": set(product(orders)),
        "spi_width": set(product(range(1, 33))),
        "spi_width_class": set(product(WIDTH_CLASSES)),
        "spi_divider_class": set(product(DIVIDER_CLASSES)),
        "spi_chip_select": set(product(range(4))),
        "spi_mode_order_width": set(product(modes, orders, WIDTH_CLASSES)),
        "spi_mode_divider": set(product(modes, DIVIDER_CLASSES)),
        "register_access": set(product(READABLE, ("read",))) | set(product(WRITABLE, write_ops)),
        "register_outcome": set(product(BUSES, OUTCOMES)),
        "write_strobe": set(product(range(16))),
        "fifo_state_operation": {
            (queue, state, op) for queue in ("tx", "rx") for state, op in FIFO_ORDINARY
        } | {("rx", state, op) for state, op in FIFO_SIMULTANEOUS},
        "irq_source_mask": set(product(IRQ_SOURCES, ("masked", "enabled"))),
        "irq_w1c": set(product(W1C_STATES)),
        "reset_transaction_state": set(product(RESET_CONDITIONS)),
        "reset_spi_stage": set(product(RESET_SPI)),
        "reset_axi_channel": set(product(RESET_AXI)),
        "abort_spi_stage": set(product(ABORT_STAGES)),
        "apb_access_spacing": set(product(APB_ACCESS)),
        "axi_write_order": set(product(AXI_ORDERS)),
        "axi_response_backpressure": set(product(AXI_PRESSURE)),
        "axi_contested_grant": set(product(AXI_GRANTS)),
    }


REACHABLE = reachable_bins()
EVENT_GROUPS = {
    "abort": "abort_spi_stage",
    "apb_access": "apb_access_spacing",
    "axi_order": "axi_write_order",
    "axi_pressure": "axi_response_backpressure",
    "axi_grant": "axi_contested_grant",
    "w1c": "irq_w1c",
}
AXI_EVENTS = ("axi_order", "axi_pressure", "axi_grant")


def classify_event(bus, fields):
    """Convert one line from a simulation monitor into bins and observed counts."""
    event, *values = fields
    counts = Counter({event: 1})
    if event == "spi":
        mode, lsb_first, width, divider, chip = map(int, values)
        if lsb_first not in (0, 1) or not 0 <= divider <= 65535:
            raise ValueError("invalid SPI order or divider")
        order = ("msb", "lsb")[lsb_first]
        if width == 1 or width == 8 or width == 32:
            width_class = str(width)
        elif width < 8:
            width_class = "2-7"
        else:
            width_class = "9-31"
        divider_class = "minimum" if divider == 0 else "maximum" if divider == 65535 else "intermediate"
        return counts, {
            "spi_mode": (mode,), "spi_order": (order,), "spi_width": (width,),
            "spi_width_class": (width_class,), "spi_divider_class": (divider_class,),
            "spi_chip_select": (chip,), "spi_mode_order_width": (mode, order, width_class),
            "spi_mode_divider": (mode, divider_class),
        }
    if event == "bus":
        write, address, strobe, error, reason = values
        if write not in ("0", "1") or error != str(int(reason != "ok")):
            raise ValueError("inconsistent bus direction or error response")
        address, strobe = int(address, 16), int(strobe, 16)
        if not 0 <= address <= 0xFFF or not 0 <= strobe <= 0xF:
            raise ValueError("invalid bus address or strobe")
        counts["write" if write == "1" else "read"] += 1
        counts["bus_error"] += int(error)
        if write == "0" and address == 0x14 and reason == "ok":
            counts["rxdata_read"] += 1
        bins = {"register_outcome": (bus, reason)}
        if reason == "ok":
            if write == "1":
                op = "write-full" if strobe == 0xF else "write-zero" if strobe == 0 else "write-partial"
                bins["write_strobe"] = (strobe,)
            else:
                op = "read"
            bins["register_access"] = (REGISTER_NAMES.get(address, hex(address)), op)
        return counts, bins
    if event == "irq":
        index, enabled = map(int, values)
        if index not in range(len(IRQ_SOURCES)) or enabled not in (0, 1):
            raise ValueError("invalid interrupt source or mask")
        return counts, {"irq_source_mask": (IRQ_SOURCES[index], ("masked", "enabled")[enabled])}
    if event == "fifo":
        return counts, {"fifo_state_operation": tuple(values)}
    if event == "reset":
        condition, = values
        if condition in RESET_AXI and bus != "axil":
            raise ValueError("AXI reset observation on APB")
        if condition in RESET_SPI:
            group = "reset_spi_stage"
        elif condition in RESET_AXI:
            group = "reset_axi_channel"
        else:
            group = "reset_transaction_state"
        return counts, {group: (condition,)}
    if event in EVENT_GROUPS:
        if event in AXI_EVENTS and bus != "axil":
            raise ValueError("AXI channel observation on APB")
        if event == "apb_access" and bus != "apb":
            raise ValueError("APB access observation on AXI")
        return counts, {EVENT_GROUPS[event]: tuple(values)}
    raise ValueError(f"unrecognized event {event}")


def collect_events(log_path, bus):
    counts = Counter()
    bins = defaultdict(set)
    final_results = []
    problems = []
    severities = {"ERROR": None, "FATAL": None}
    fault = {"injection": None, "injection_line": 0, "recovery_line": 0, "detection_line": 0,
             "checked_rx_reads_after_detection": 0}
    with log_path.open(encoding="utf-8", errors="replace") as log:
        for number, line in enumerate(log, start=1):
            line = line.strip()
            if line == "RP_COV" or line.startswith("RP_COV "):
                try:
                    increment, observed = classify_event(bus, line.split()[1:])
                    for group, item in observed.items():
                        if item not in REACHABLE[group]:
                            raise ValueError(f"undefined or unreachable bin {group} {item}")
                except (IndexError, ValueError) as exc:
                    problems.append(f"{line}: {exc}")
                    continue
                counts.update(increment)
                if fault["detection_line"]:
                    fault["checked_rx_reads_after_detection"] += increment["rxdata_read"]
                for group, item in observed.items():
                    bins[group].add(item)
            elif line.startswith("RP_RESULT"):
                match = RESULT.fullmatch(line)
                if match:
                    final_results.append(match.groups())
                else:
                    problems.append(f"malformed completion marker: {line}")
            elif line in INJECTIONS:
                if fault["injection"] is not None:
                    problems.append("multiple fault injection markers")
                fault["injection"] = INJECTIONS[line]
                fault["injection_line"] = number
            elif line.startswith("RP_INJECT"):
                problems.append(f"unrecognized fault injection marker: {line}")
            elif line == "RP_RECOVERY MISO_NORMAL":
                if fault["recovery_line"]:
                    problems.append("multiple MISO recovery markers")
                fault["recovery_line"] = number
            else:
                match = re.fullmatch(r"UVM_(ERROR|FATAL)\s*:\s*(\d+)", line)
                if match:
                    severities[match[1]] = int(match[2])
                elif fault["injection"] and not fault["detection_line"]:
                    mismatch = SCOREBOARD_READ_ERROR.match(line)
                    if mismatch and (fault["injection"] == "scoreboard" or int(mismatch[1], 16) == 0x14):
                        fault["detection_line"] = number
    return counts, bins, final_results, problems, severities, fault


def run_seed(binary, bus, seed, directory, timeout, code_coverage, injection):
    case = f"{bus}-{seed}" + (f"-{injection}" if injection else "")
    log_path = directory / f"{case}.log"
    coverage_path = directory / f"{case}.dat"
    command = [str(binary), f"+RP_BUS={bus}", f"+RP_SEED={seed}", f"+verilator+seed+{seed}"]
    command.append(f"+verilator+coverage+file+{coverage_path}")
    if injection:
        command.append(FAULTS[injection])
    trial = {
        "interface": bus, "seed": seed, "command": command, "log": str(log_path),
        "started": False, "exit_code": None, "status": "fail", "diagnostics": [],
    }
    if injection:
        trial["fault"] = injection
    started_at = time.monotonic()
    with log_path.open("wb") as log:
        try:
            trial["exit_code"] = subprocess.run(
                command, cwd=directory, stdout=log, stderr=subprocess.STDOUT,
                timeout=timeout, check=False,
            ).returncode
            trial["started"] = True
        except subprocess.TimeoutExpired:
            trial["started"] = True
            trial["status"] = "timeout"
            trial["diagnostics"].append(f"simulation exceeded {timeout:g} seconds")
        except OSError as exc:
            trial["status"] = "launch_error"
            trial["diagnostics"].append(str(exc))
    trial["wall_seconds"] = round(time.monotonic() - started_at, 3)
    if not code_coverage:
        coverage_path.unlink(missing_ok=True)
    counts, bins, final_results, problems, severities, fault = collect_events(log_path, bus)
    trial["transactions"] = {key: counts[key] for key in ("bus", "read", "write", "bus_error", "spi")}
    trial["uvm_errors"] = severities["ERROR"]
    trial["uvm_fatals"] = severities["FATAL"]
    trial["diagnostics"].extend(problems)
    if trial["status"] in ("timeout", "launch_error"):
        return trial, {}, None
    if injection:
        trial["fault_evidence"] = fault
        if fault["injection"] != injection:
            trial["diagnostics"].append("expected injection marker missing")
        if not trial["exit_code"]:
            trial["diagnostics"].append("fault injection returned exit status zero")
        if not fault["detection_line"]:
            trial["diagnostics"].append("missing scoreboard read mismatch for the injected fault")
        expected_errors = 1 if injection == "scoreboard" else 2
        if severities != {"ERROR": expected_errors, "FATAL": 0}:
            trial["diagnostics"].append("unexpected UVM severity counts in the fault experiment")
        if injection == "miso" and not (
            fault["injection_line"] < fault["recovery_line"] < fault["detection_line"] and
            fault["checked_rx_reads_after_detection"] > 0 and counts["spi"] > 1
        ):
            trial["diagnostics"].append("missing isolated MISO restore, RXDATA detection or checked follow-up read")
        if len(final_results) != 1 or (
            final_results[0][0], int(final_results[0][1])
        ) != (bus, seed):
            trial["diagnostics"].append("negative scenario did not complete for the requested interface and seed")
        else:
            _, _, errors, fatals, bus_count, spi_count = final_results[0]
            if (int(errors), int(fatals)) != (severities["ERROR"], severities["FATAL"]):
                trial["diagnostics"].append("UVM severity summary disagrees with negative completion marker")
            trial["completed_transactions"] = {"bus": int(bus_count), "spi": int(spi_count)}
    else:
        if trial["exit_code"] != 0:
            trial["diagnostics"].append(f"simulation returned {trial['exit_code']}")
        if fault["injection"] or fault["recovery_line"]:
            trial["diagnostics"].append("unexpected scoreboard fault injection")
        if len(final_results) != 1:
            trial["diagnostics"].append(f"expected one completion marker, found {len(final_results)}")
        else:
            result_bus, result_seed, errors, fatals, bus_count, spi_count = final_results[0]
            trial["uvm_errors"], trial["uvm_fatals"] = int(errors), int(fatals)
            if (result_bus, int(result_seed)) != (bus, seed):
                trial["diagnostics"].append("completion marker disagrees with requested interface or seed")
            if any(severities[k] != trial[field] for k, field in (("ERROR", "uvm_errors"), ("FATAL", "uvm_fatals"))):
                trial["diagnostics"].append("UVM severity summary disagrees with completion marker")
            if trial["uvm_errors"] or trial["uvm_fatals"]:
                trial["diagnostics"].append("UVM reported errors or fatals")
            if (int(bus_count), int(spi_count)) != (counts["bus"], counts["spi"]):
                trial["diagnostics"].append("completion marker disagrees with monitored transaction counts")
        if not counts["bus"] or not counts["spi"]:
            trial["diagnostics"].append("no completed bus or SPI transactions")
        if code_coverage and not coverage_path.exists():
            trial["diagnostics"].append("native Verilator coverage file missing")
    if trial["diagnostics"]:
        return trial, {}, None
    trial["status"] = "pass"
    if injection:
        return trial, {}, None
    if code_coverage:
        trial["native_coverage"] = str(coverage_path)
        return trial, bins, coverage_path
    return trial, bins, None


def percentage(covered, total):
    return round(100 * covered / total, 2) if total else None


def functional_summary(observations):
    groups = {}
    for group, defined in REACHABLE.items():
        seen = observations[group]
        groups[group] = {
            "covered": len(seen), "reachable": len(defined),
            "percent": percentage(len(seen), len(defined)),
            "uncovered": sorted(defined - seen),
        }
    covered = sum(group["covered"] for group in groups.values())
    total = sum(group["reachable"] for group in groups.values())
    return {
        "method": "Transaction-based coverage from simulation monitors and checked model events",
        "tool_limit": "Verilator 5.048 reports COVERIGN for class covergroups, named bins, and crosses.",
        "scope": "Advanced testbench with both wrappers, 12-bit addresses, FIFO depth 3, and four chip selects",
        "covered": covered, "reachable": total, "percent": percentage(covered, total),
        "groups": groups, "exclusions": EXCLUSIONS,
    }


def load_native_rtl(path):
    """Read native Verilator SystemC::Coverage-3 counters for synthesizable RTL only."""
    points = {}
    with path.open(encoding="utf-8") as coverage:
        if coverage.readline().strip() != "# SystemC::Coverage-3":
            raise ValueError(f"{path}: unsupported Verilator coverage format")
        for row in coverage:
            row = row.rstrip("\n")
            if not row.startswith("C '"):
                raise ValueError(f"{path}: invalid Verilator coverage row")
            key, count = row[3:].rsplit("' ", 1)
            fields = dict(field.split("\x02", 1) for field in key.split("\x01") if field)
            source_path = (REPO / fields["f"]).resolve()
            if source_path.is_relative_to(REPO / "rtl"):
                relative = str(source_path.relative_to(REPO))
                hits = int(count)
                if hits < 0:
                    raise ValueError(f"{path}: invalid hit count")
                points[key] = (relative, fields["t"], hits)
    if not points:
        raise ValueError(f"{path}: no production RTL coverage points")
    return points


def code_summary(paths, directory):
    merged = {}
    for path in paths:
        points = load_native_rtl(path)
        for key, (source, kind, hits) in points.items():
            merged[key] = (source, kind, hits + merged.get(key, (None, None, 0))[2])
    if not merged:
        raise ValueError("no native coverage data from successful simulations")
    totals = defaultdict(Counter)
    uncovered = defaultdict(Counter)
    for source, kind, hits in merged.values():
        totals[source][kind] += 1
        if hits == 0:
            uncovered[source][kind] += 1
    files = {}
    all_types = sorted({kind for kinds in totals.values() for kind in kinds} | {"line", "branch", "toggle"})
    aggregate = {kind: {"covered": 0, "instrumented": 0} for kind in all_types}
    for source, kinds in sorted(totals.items()):
        files[source] = {}
        for kind, total in sorted(kinds.items()):
            covered = total - uncovered[source][kind]
            files[source][kind] = {
                "covered": covered, "instrumented": total, "percent": percentage(covered, total),
            }
            aggregate[kind]["covered"] += covered
            aggregate[kind]["instrumented"] += total
    for totals in aggregate.values():
        totals["percent"] = percentage(totals["covered"], totals["instrumented"])
    merged_path = directory / "rtl-coverage.dat"
    with merged_path.open("w", encoding="utf-8") as data:
        data.write("# SystemC::Coverage-3\n")
        for key, (_, _, count) in sorted(merged.items()):
            data.write(f"C '{key}' {count}\n")
    return {
        "status": "measured",
        "method": "Native Verilator instrumentation points with at least one hit, grouped by point type",
        "scope": "Synthesizable RTL exercised through both peripheral instances",
        "runs": len(paths), "by_type": aggregate, "by_file": files, "merged_native_data": str(merged_path),
        "limitations": (
            "Verilator line counters are native source block/line points. Branch counters are "
            "instrumented decisions. Toggle points represent the instrumented bit and direction. "
            "Verilator can combine same-parameter instances and omit optimized, local, or wide signals."
        ),
    }


def write_json(path, value):
    path.write_text(json.dumps(value, indent=2) + "\n", encoding="utf-8")


def report_text(summary, functional, code):
    mode = "fault injection" if summary["negative"] else "UVM regression"
    parts = [f"# RegiPulse {mode}", "", f"Overall result **{summary['status'].upper()}**.", ""]
    first_column = "| Fault " if summary["negative"] else ""
    first_rule = "| --- " if summary["negative"] else ""
    columns = "| Interface | Seed | Result | Exit status | Bus transfers | SPI frames | UVM errors | UVM fatals |"
    parts.append(first_column + columns)
    parts.append(first_rule + "| --- | ---: | --- | ---: | ---: | ---: | ---: | ---: |")
    for test in summary["tests"]:
        metrics = test.get("completed_transactions", test["transactions"])
        errors = test["uvm_errors"] if test["uvm_errors"] is not None else "unknown"
        fatals = test["uvm_fatals"] if test["uvm_fatals"] is not None else "unknown"
        exit_code = test["exit_code"] if test["exit_code"] is not None else "unavailable"
        fault = f"| {test['fault']} " if summary["negative"] else ""
        parts.append(
            fault + f"| {test['interface']} | {test['seed']} | {test['status']} | {exit_code} | {metrics['bus']} | "
            f"{metrics['spi']} | {errors} | {fatals} |"
        )
    failures = [test for test in summary["tests"] if test["status"] != "pass"]
    if failures:
        parts.extend(("", "## Failures", ""))
        for test in failures:
            details = " / ".join(test["diagnostics"])
            parts.append(f"- {test['interface']} seed {test['seed']} — {details}. Log `{test['log']}`.")
    if summary["negative"]:
        parts.extend((
            "", "Each fault case requires an injection marker, an observed scoreboard mismatch and a nonzero exit.",
            "The MISO case also requires detected RXDATA corruption and a successful later RXDATA comparison.",
        ))
        return "\n".join(parts) + "\n"
    parts.extend((
        "", "## Functional coverage", "",
        f"{functional['covered']} of {functional['reachable']} reachable bins hit ({functional['percent']:.2f}%).",
        "Only completed, passing simulations contributed observations.", "",
        "| Group | Covered | Reachable |", "| --- | ---: | ---: |",
    ))
    for name, group in functional["groups"].items():
        parts.append(f"| {name} | {group['covered']} | {group['reachable']} |")
    parts.extend(("", functional["tool_limit"],
                  "See `functional-coverage.json` for the missing bins and exclusion rationale.",
                  "", "## Code coverage", ""))
    if code["status"] == "measured":
        parts.extend(("| Native point type | Hit | Instrumented | Coverage |", "| --- | ---: | ---: | ---: |"))
        for name, metric in code["by_type"].items():
            percent = f"{metric['percent']:.2f}%" if metric["percent"] is not None else "unavailable"
            parts.append(f"| {name} | {metric['covered']} | {metric['instrumented']} | {percent} |")
        parts.extend(("", "See `code-coverage.json` for per-file results and measurement limits."))
    else:
        parts.append(code.get("reason", "Native simulation code coverage was not requested."))
    if summary["minimum_functional"] is not None:
        parts.extend(("", f"Required functional coverage {summary['minimum_functional']:g}%."))
    return "\n".join(parts) + "\n"


def arguments():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apb", type=Path, help="compiled UVM testbench with APB4 support")
    parser.add_argument("--axil", type=Path, help="compiled UVM testbench with AXI4-Lite support")
    parser.add_argument("--output", type=Path, required=True, help="diagnostics and report directory")
    parser.add_argument("--profile", choices=("quick", "full"), default="quick")
    parser.add_argument("--interface", choices=BUSES, help="run only one interface")
    parser.add_argument("--seed", type=int, help="run only this simulator and scenario seed")
    parser.add_argument("--timeout", type=float, default=60, help="wall-clock timeout per seed, seconds")
    parser.add_argument("--jobs", type=int, default=2)
    parser.add_argument("--coverage", action="store_true", help="collect native Verilator code coverage")
    parser.add_argument("--minimum-functional", type=float, help="fail below this reachable-bin percentage")
    parser.add_argument(
        "--negative", action="store_true", help="verify scoreboard and MISO fault detection in each wrapper",
    )
    args = parser.parse_args()
    buses = (args.interface,) if args.interface else BUSES
    for bus in buses:
        binary = getattr(args, bus)
        if binary is None:
            parser.error(f"--{bus} is required for the selected interfaces")
    if args.seed is not None and not 0 < args.seed < 2**31:
        parser.error("--seed must be in 1..2147483647")
    if args.jobs < 1 or not math.isfinite(args.timeout) or args.timeout <= 0:
        parser.error("--jobs and --timeout must be positive")
    if args.minimum_functional is not None and not 0 <= args.minimum_functional <= 100:
        parser.error("--minimum-functional must be in 0..100")
    if args.negative and (args.coverage or args.minimum_functional is not None):
        parser.error("coverage requires passing simulations and cannot be combined with --negative")
    return args, buses


def main():
    args, buses = arguments()
    seeds = FULL_SEEDS if args.profile == "full" else QUICK_SEEDS
    if args.seed is not None:
        seeds = (args.seed,)
    elif args.negative:
        seeds = (NEGATIVE_SEED,)
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    run_dir = Path(tempfile.mkdtemp(prefix="runs-", dir=output))
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    injections = tuple(FAULTS) if args.negative else (None,)
    requested = list(product(buses, seeds, injections))
    observations = defaultdict(set)
    results = []
    paths = []
    with ThreadPoolExecutor(max_workers=args.jobs) as workers:
        futures = [workers.submit(
            run_seed, getattr(args, bus).resolve(), bus, seed, run_dir,
            args.timeout, args.coverage, injection,
        ) for bus, seed, injection in requested]
        for task in futures:
            test, monitored_bins, native_path = task.result()
            results.append(test)
            for group, bins in monitored_bins.items():
                observations[group].update(bins)
            if native_path is not None:
                paths.append(native_path)
            case = f" {test['fault']}" if args.negative else ""
            print(f"{test['interface']} seed {test['seed']}{case} {test['status']} (log {test['log']})", flush=True)
    functional = functional_summary(observations)
    code = {"status": "not_requested"}
    if args.coverage:
        try:
            code = code_summary(paths, run_dir)
        except (OSError, ValueError, KeyError) as exc:
            code = {"status": "unavailable", "reason": str(exc)}
    if not args.negative:
        write_json(output / "functional-coverage.json", functional)
        write_json(output / "code-coverage.json", code)
    minimum_met = (
        args.minimum_functional is None or
        100 * functional["covered"] >= args.minimum_functional * functional["reachable"]
    )
    passed = (
        all(test["status"] == "pass" for test in results) and minimum_met and
        code["status"] != "unavailable"
    )
    status_by_interface = {}
    for bus in buses:
        tests = [test for test in results if test["interface"] == bus]
        passing = [test for test in tests if test["status"] == "pass"]
        status_by_interface[bus] = {
            "executed_seeds": sorted({test["seed"] for test in tests if test["started"]}),
            "passing_seeds": sorted({test["seed"] for test in passing}),
            "transactions": {key: sum(t["transactions"][key] for t in passing) for key in tests[0]["transactions"]},
        }
    summary = {
        "status": "pass" if passed else "fail", "profile": args.profile, "negative": args.negative,
        "timeout_seconds": args.timeout, "minimum_functional": args.minimum_functional,
        "functional_target_met": minimum_met if args.minimum_functional is not None else None,
        "by_interface": status_by_interface, "tests": results,
    }
    write_json(output / "summary.json", summary)
    (output / "report.md").write_text(report_text(summary, functional, code), encoding="utf-8")
    print(f"Report {output / 'report.md'}")
    return 0 if passed else 1


if __name__ == "__main__":
    raise SystemExit(main())

#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Execute RegiPulse SBY tasks and report the actual property statuses."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import tempfile
from time import monotonic


ROOT = Path(__file__).resolve().parent.parent
QUICK_TASKS = {
    "apb_prove", "apb_cover", "axi_prove", "axi_cover", "fifo_depth3_prove",
    "fifo_depth3_cover", "irq_prove", "irq_cover", "register_prove",
    "register_cover", "spi_prove", "spi_cover",
}


@dataclass(frozen=True)
class Task:
    name: str
    config: Path
    mode: str
    engine: str
    depth: int | None
    timeout: int

    @property
    def method(self):
        if self.mode == "prove":
            return "PDR safety proof" if self.engine == "abc pdr" else "k-induction safety proof"
        if self.mode == "cover":
            return "Bounded reachability"
        return "Bounded model checking"


def capture(command):
    return subprocess.run(command, cwd=ROOT, capture_output=True, text=True, timeout=15, check=True).stdout


def discover_tasks(sby):
    tasks = {}
    for config in sorted((ROOT / "formal").glob("*.sby")):
        relative_config = config.relative_to(ROOT)
        for name in capture([sby, "--dumptasks", str(relative_config)]).split():
            sections = {}
            for line in capture([sby, "--dumpcfg", str(relative_config), name]).splitlines():
                if line.startswith("[") and line.endswith("]"):
                    section = sections.setdefault(line[1:-1], [])
                elif line and not line.startswith("#"):
                    section.append(line)
            options = dict(line.split(maxsplit=1) for line in sections["options"])
            depth = int(options["depth"]) if "depth" in options else None
            if name in tasks:
                raise ValueError(f"Duplicate task name {name}")
            tasks[name] = Task(name, relative_config, options["mode"], sections["engines"][0],
                               depth, int(options["timeout"]))
    return tasks


def tool_version(command, *, first_line=False):
    try:
        return capture(command).strip().splitlines()[0 if first_line else -1]
    except (OSError, subprocess.SubprocessError, IndexError) as error:
        return f"unavailable ({error})"


def property_statuses(sby, directory, task, diagnostic):
    if not (directory / "status.sqlite").is_file():
        return []
    try:
        output = capture([sby, "--status", "--statusfmt", "jsonl", str(directory)])
        properties = []
        for line in output.splitlines():
            if not line.startswith("{"):
                continue
            record = json.loads(line)
            if record.get("task_name") != task.name:
                continue
            wanted_kind = "COVER" if task.mode == "cover" else "ASSERT"
            if record.get("kind") == wanted_kind:
                properties.append(record)
        return properties
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        diagnostic.append(f"Property status extraction failed: {error}")
        return []


def run_task(task, output, run_directory, sby, yosys):
    directory = run_directory / task.name
    console = run_directory / f"{task.name}.log"
    command = [sby, "-d", str(directory), "--yosys", yosys, str(task.config), task.name]
    elapsed = monotonic()
    status = "ERROR"
    diagnostic = []
    returncode = None
    try:
        with console.open("w", encoding="utf-8") as stream:
            process = subprocess.Popen(command, cwd=ROOT, stdout=stream, stderr=subprocess.STDOUT,
                                       start_new_session=True)
            try:
                returncode = process.wait(timeout=task.timeout + 30)
            except subprocess.TimeoutExpired:
                os.killpg(process.pid, signal.SIGKILL)
                returncode = process.wait()
                status = "TIMEOUT"
                diagnostic.append("Runner watchdog terminated the SBY process group")
        if status != "TIMEOUT":
            result_path = directory / "status"
            if result_path.is_file():
                status = result_path.read_text(encoding="utf-8").split()[0]
            else:
                diagnostic.append("SBY did not write a task status")
    except (OSError, IndexError) as error:
        diagnostic.append(f"Could not execute or read task status: {error}")
    properties = property_statuses(sby, directory, task, diagnostic)
    if status == "PASS" and (returncode != 0 or not properties or diagnostic or
                             any(record["status"] != "PASS" for record in properties)):
        status = "ERROR"
        diagnostic.append("Successful SBY exit and complete passing property records are required")
    witness_files = sorted(str(path.relative_to(output)) for path in directory.glob("engine_*/*.vcd"))
    log = console.read_text(encoding="utf-8", errors="replace") if console.exists() else ""
    induction = re.findall(r"Trying induction in step (\d+)", log)
    result = {
        "task": task.name, "configuration": str(task.config), "mode": task.mode,
        "method": task.method, "engine": task.engine, "depth": task.depth,
        "induction_step": int(induction[-1]) if induction and status == "PASS" else None,
        "status": status, "elapsed_seconds": round(monotonic() - elapsed, 2),
        "timeout_seconds": task.timeout, "exit_status": returncode, "diagnostics": diagnostic,
        "command": command, "log": str(console.relative_to(output)),
        "properties": properties, "witnesses": witness_files,
    }
    print(f"{task.name}: {status} ({len(properties)} properties)", flush=True)
    return result


def write_results(path, run_directory, profile, versions, results):
    success = bool(results) and all(result["status"] == "PASS" for result in results)
    outcome = "PASS" if success else "FAIL"
    report = {"profile": profile, "status": outcome, "tool_versions": versions, "tasks": results}
    json_path = run_directory / "results.json"
    json_path.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    json_path.replace(path / "results.json")

    lines = ["# RegiPulse formal verification results", "", f"Overall result **{outcome}** ({profile}).",
             "", "## Tools", ""]
    lines.extend(f"- **{name}** {version}" for name, version in versions.items())
    lines.extend(["", "## Tasks", "",
                  "| Task | Method | Engine | Configured depth | Property results | Result |",
                  "| --- | --- | --- | ---: | ---: | --- |"])
    for result in results:
        properties = result["properties"]
        passed = sum(record["status"] == "PASS" for record in properties)
        lines.append(f"| [{result['task']}]({result['log']}) | {result['method']} | "
                     f"`{result['engine']}` | {result['depth'] or '—'} | "
                     f"{passed}/{len(properties)} | {result['status']} |")
    lines.extend(["", "A passing PDR or k-induction task proves its safety assertions without a time bound. "
                  "The depth in a k-induction row is its configured search limit. BMC and reachability "
                  "results apply to the listed bound. See `results.json` for every property status.",
                  "", "## Reachability and counterexamples", ""])
    for result in results:
        records = [record for record in result["properties"]
                   if record["kind"] == "COVER" or record["status"] != "PASS"]
        if not records and not result["diagnostics"]:
            continue
        lines.extend([f"### {result['task']}", ""])
        for record in sorted(records, key=lambda entry: entry["name"]):
            detail = f" at solver step {record['depth']}" if "depth" in record else ""
            lines.append(f"- `{record['name']}` {record['status']}{detail}")
        lines.extend(f"- {diagnostic}" for diagnostic in result["diagnostics"])
        lines.extend(["", "Witness waveforms and complete logs are in the task directory.", ""])
    markdown_path = run_directory / "results.md"
    markdown_path.write_text("\n".join(lines) + "\n", encoding="utf-8")
    markdown_path.replace(path / "results.md")
    return success


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build-dir", type=Path, default=ROOT / "build" / "formal")
    parser.add_argument("--sby", default="sby")
    parser.add_argument("--yosys", default="yosys")
    parser.add_argument("--jobs", type=int, default=2)
    selection = parser.add_mutually_exclusive_group()
    selection.add_argument("--quick", action="store_true")
    selection.add_argument("--task", action="append")
    args = parser.parse_args()
    if args.jobs < 1:
        parser.error("--jobs must be positive")
    try:
        tasks = discover_tasks(args.sby)
    except (OSError, KeyError, ValueError, subprocess.SubprocessError) as error:
        parser.error(f"Cannot read the SymbiYosys task configurations: {error}")
    selected = set(args.task) if args.task else QUICK_TASKS if args.quick else set(tasks)
    if not selected:
        parser.error("No formal tasks were found")
    if selected - tasks.keys():
        parser.error(f"Unknown formal tasks: {', '.join(sorted(selected - tasks.keys()))}")
    output = args.build_dir.resolve()
    output.mkdir(parents=True, exist_ok=True)
    run_directory = Path(tempfile.mkdtemp(prefix="run-", dir=output))
    versions = {
        "SymbiYosys": tool_version([args.sby, "--version"]),
        "Yosys": tool_version([args.yosys, "-V"]),
        "ABC": tool_version(["yosys-abc", "-c", "version"]),
        "Bitwuzla": tool_version(["bitwuzla", "--version"]),
        "Yices (PDR witness reconstruction)": tool_version(["yices-smt2", "--version"], first_line=True),
    }
    chosen = [task for name, task in tasks.items() if name in selected]
    with ThreadPoolExecutor(max_workers=args.jobs) as workers:
        results = list(workers.map(
            lambda task: run_task(task, output, run_directory, args.sby, args.yosys), chosen))
    profile = "selected tasks" if args.task else "quick" if args.quick else "full"
    return 0 if write_results(output, run_directory, profile, versions, results) else 1


if __name__ == "__main__":
    raise SystemExit(main())

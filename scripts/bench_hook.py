#!/usr/bin/env python3
"""Times the release tocsin-hook on non-red events against the SPEC 13 budget (p95 under 30 ms).

Runs the binary as Claude Code does, one process per event with the payload on stdin, on the payloads
captured in step 1.2, moved into a temporary project with its own Tocsin folder (--root) and home.
No app is listening, as when the app is closed: events are still journaled and sent without waiting.
Usage: scripts/bench_hook.py path/to/tocsin-hook [--runs N] [--budget-ms MS]
"""

import argparse
import json
import os
import statistics
import subprocess
import sys
import tempfile
import time
from pathlib import Path

BUDGET_MS: float = 30.0
WARMUP_RUNS: int = 3
CAPTURED_PROJECT: str = "/private/tmp/tocsin-probe"
PAYLOADS: Path = Path(__file__).resolve().parent.parent / "Tests" / "fixtures" / "payloads"


def payload(name: str, project: Path, **changes: object) -> dict:
    text: str = (PAYLOADS / f"{name}.json").read_text().replace(CAPTURED_PROJECT, str(project))
    data: dict = json.loads(text)
    tool_input: dict | None = changes.pop("tool_input", None)  # type: ignore[assignment]
    data.update(changes)
    if tool_input:
        data["tool_input"] = {**data.get("tool_input", {}), **tool_input}
    return data


def training_script() -> str:
    lines: list[str] = ["import os", "import subprocess", ""]
    for i in range(60):
        lines += [f"def step_{i}(value: int) -> int:", f"    subprocess.run(['echo', 'step {i}'], check=True)", "    return value * 2", ""]
    return "\n".join(lines) + "\n"


def cases(project: Path) -> list[tuple[str, dict]]:
    return [
        ("Bash pre, normal (echo hello)", payload("bash-pre", project)),
        ("Bash pre, yellow (background job)", payload("bash-pre-background", project)),
        ("Bash pre, script (python3 train.py)", payload("bash-pre", project, tool_input={"command": "python3 train.py"})),
        ("Bash pre, subagent", payload("bash-pre-subagent", project)),
        ("Edit pre, in the project", payload("edit-pre", project)),
        ("WebSearch pre", payload("websearch-pre", project)),
        ("Read pre, not journaled", payload("read-pre", project)),
        ("Bash post", payload("bash-post", project)),
        ("Bash post, failure", payload("bash-post-failure", project)),
        ("Stop, nothing pending", payload("stop", project)),
    ]


def run_once(binary: Path, root: Path, environment: dict[str, str], data: bytes) -> tuple[float, bytes]:
    start: float = time.perf_counter()
    completed: subprocess.CompletedProcess[bytes] = subprocess.run(
        [str(binary), "--root", str(root)], input=data, capture_output=True, env=environment, check=False
    )
    elapsed: float = (time.perf_counter() - start) * 1000
    if completed.returncode != 0:
        raise RuntimeError(f"exit {completed.returncode}: {completed.stderr.decode(errors='replace')}")
    return elapsed, completed.stdout


def main() -> int:
    parser: argparse.ArgumentParser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("binary", type=Path, help="the release tocsin-hook binary")
    parser.add_argument("--runs", type=int, default=100)
    parser.add_argument("--budget-ms", type=float, default=BUDGET_MS)
    arguments: argparse.Namespace = parser.parse_args()

    with tempfile.TemporaryDirectory(prefix="tocsin-bench-hook-") as folder:
        base: Path = Path(os.path.realpath(folder))
        home: Path = base / "home"
        project: Path = home / "proj"
        root: Path = base / "t"
        (project / ".git").mkdir(parents=True)
        root.mkdir()
        (project / "train.py").write_text(training_script())
        (project / "notes.txt").write_text("one\n")
        environment: dict[str, str] = {**os.environ, "HOME": str(home)}

        print(f"{'event':40} {'first':>8} {'median':>8} {'p95':>8}")
        over: list[str] = []
        for label, data in cases(project):
            timings: list[float] = []
            first: float = 0.0
            for run in range(WARMUP_RUNS + arguments.runs):
                # Each run is a new call, as Claude Code would send it
                data["tool_use_id"] = f"toolu_bench_{run}"
                elapsed, output = run_once(arguments.binary, root, environment, json.dumps(data).encode())
                if output:
                    print(f"{label}: unexpected output {output!r}", file=sys.stderr)
                    return 1
                if run == 0:
                    first = elapsed
                if run >= WARMUP_RUNS:
                    timings.append(elapsed)
            timings.sort()
            p95: float = timings[max(0, int(len(timings) * 0.95) - 1)]
            print(f"{label:40} {first:8.2f} {statistics.median(timings):8.2f} {p95:8.2f}")
            if p95 > arguments.budget_ms:
                over.append(label)

    if over:
        print(f"Over budget (p95 above {arguments.budget_ms:g} ms): {', '.join(over)}")
        return 1
    print(f"Every non-red event is under {arguments.budget_ms:g} ms (p95, {arguments.runs} runs each).")
    return 0


if __name__ == "__main__":
    sys.exit(main())

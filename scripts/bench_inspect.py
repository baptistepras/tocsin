#!/usr/bin/env python3
"""Times script inspection on typical scripts (a few hundred lines) against the SPEC 5.11 budget.

Writes a small project with one script per kind into a temporary folder, runs the release
tocsin-bench binary on it, prints a table and exits 1 when a script command is over budget.
Usage: scripts/bench_inspect.py path/to/tocsin-bench [--runs N] [--budget-ms MS]
"""

import argparse
import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

BUDGET_MS: float = 10.0
# Files near the 1 MB cap: no 10 ms target, but the time must stay linear in the size.
STRESS_BUDGET_MS: float = 2000.0
STRESS_BYTES: int = 1_000_000


def python_script() -> str:
    lines: list[str] = ["#!/usr/bin/env python3", '"""Training job."""', "import os", "import subprocess", "import json", ""]
    for i in range(40):
        lines += [
            f"def step_{i}(config: dict, path: str) -> int:",
            f'    """Step {i} of the pipeline."""',
            f"    value = config.get('alpha_{i}', {i}) * 2  # scale",
            f"    name = f\"run-{{value}}-{i}\"",
            f"    if value > {i * 3}:",
            f"        subprocess.run(['echo', name, str(value)], check=True)",
            "    return value",
            "",
        ]
    lines += ["if __name__ == '__main__':", "    os.system('ls -la data')", "    print(json.dumps({'done': True}))"]
    return "\n".join(lines) + "\n"


def shell_script() -> str:
    lines: list[str] = ["#!/bin/bash", "set -euo pipefail", 'ROOT="$(cd "$(dirname "$0")" && pwd)"', ""]
    for i in range(30):
        lines += [
            f"step_{i}() {{",
            f'  echo "step {i}" >&2',
            f'  if [ -f "out/file_{i}.txt" ]; then',
            f'    grep -c pattern "out/file_{i}.txt" | tee -a out/counts.log',
            "  fi",
            f'  for f in src/*.py; do wc -l "$f"; done',
            "}",
            f"step_{i}",
            "",
        ]
    lines += ["ls -la src | sort | head -20", 'echo "done in $SECONDS s"']
    return "\n".join(lines) + "\n"


def javascript_script() -> str:
    lines: list[str] = ["const { execSync, spawnSync } = require('child_process');", "const fs = require('fs');", ""]
    for i in range(35):
        lines += [
            f"function task{i}(options) {{",
            f"  // Task {i}",
            f"  const name = `task-${{options.prefix}}-{i}`;",
            f"  if (options.verbose) console.log(name, {i});",
            f"  const out = spawnSync('echo', [name, '{i}']);",
            "  return out.status === 0;",
            "}",
            "",
        ]
    lines += ["execSync('ls -la dist');", "module.exports = { task0 };"]
    return "\n".join(lines) + "\n"


def ruby_script() -> str:
    lines: list[str] = ["require 'json'", ""]
    for i in range(40):
        lines += [f"def task_{i}(value)", f"  # Task {i}", f"  puts \"value #{{value}} {i}\"", f"  system('echo', 'task_{i}') if value > {i}",
                  "end", ""]
    lines += ["out = `ls -la`", "puts out"]
    return "\n".join(lines) + "\n"


def makefile() -> str:
    lines: list[str] = ["BUILD := build", "PYTHON ?= python3", "VERSION := $(shell git describe --tags --always)", "",
                        ".PHONY: all clean test lint", "", "all: lint test package", ""]
    for i in range(25):
        lines += [f"target{i}: $(BUILD)/stamp", f"\t@echo building {i}", f"\t$(PYTHON) -m compileall src/part{i}", ""]
    lines += ["$(BUILD)/stamp:", "\tmkdir -p $(BUILD) && touch $@", "",
              "lint:", "\t$(PYTHON) -m ruff check src", "",
              "test: " + " ".join(f"target{i}" for i in range(25)), "\t$(PYTHON) -m pytest -q", "",
              "package:", "\ttar czf $(BUILD)/app-$(VERSION).tar.gz src", "",
              "clean:", "\trm -rf $(BUILD)"]
    return "\n".join(lines) + "\n"


def package_json() -> str:
    scripts: dict[str, str] = {f"step{i}": f"node scripts/step{i}.js --flag {i}" for i in range(20)}
    scripts["build"] = " && ".join(f"npm run step{i}" for i in range(3)) + " && tsc -p ."
    scripts["prebuild"] = "rm -rf dist/cache"
    return json.dumps({"name": "bench", "private": True, "scripts": scripts}, indent=2) + "\n"


def notebook() -> str:
    cells: list[dict[str, object]] = []
    for i in range(25):
        cells.append({"cell_type": "markdown", "metadata": {}, "source": [f"## Part {i}\n", "Some explanation."]})
        cells.append({"cell_type": "code", "metadata": {}, "outputs": [], "execution_count": i,
                      "source": [f"import numpy as np\n", f"x_{i} = np.arange({i})\n", f"!ls data/part{i}\n",
                                 f"print(x_{i}.sum())\n", f"result_{i} = {{'n': {i}}}"]})
    return json.dumps({"cells": cells, "metadata": {"kernelspec": {"language": "python", "name": "python3"}},
                       "nbformat": 4, "nbformat_minor": 5})


def justfile() -> str:
    lines: list[str] = ['remote := "origin"', ""]
    for i in range(30):
        lines += [f"step{i}:", f"    echo step {i}", f"    cargo check -p part{i}", ""]
    lines += ["deploy: " + " ".join(f"step{i}" for i in range(30)), "    echo deploying to {{remote}}"]
    return "\n".join(lines) + "\n"


def fill(line: str, size: int = STRESS_BYTES) -> str:
    """Repeats a line up to just under `size` bytes."""
    return line * ((size - 1) // len(line))


def stress_files() -> dict[str, str]:
    """Hostile or huge scripts just under the size cap, with the command that runs each."""
    return {
        "unclosed.py": "import os\n" + fill("os.system(subprocess.run([f'x{y}', \n"),
        "calls.py": "import subprocess\n" + fill("subprocess.run(['echo', 'value'], check=True)\n"),
        "long.sh": "#!/bin/bash\n" + fill('grep -c pattern "out/file.txt" | tee -a out/counts.log\n'),
        "strings.xyz": fill('say "some text with spaces in it" then "rm -rf build"\n'),
    }


STRESS_COMMANDS: list[str] = ["python3 unclosed.py", "python3 calls.py", "bash long.sh", "./strings.xyz"]


def write_project(root: Path) -> list[str]:
    """Writes the scripts and returns the commands to time."""
    files: dict[str, str] = {
        "train.py": python_script(), "build.sh": shell_script(), "build.js": javascript_script(), "task.rb": ruby_script(),
        "Makefile": makefile(), "package.json": package_json(), "analysis.ipynb": notebook(), "justfile": justfile(),
    }
    (root / ".git").mkdir()
    (root / "src").mkdir()
    (root / "out").mkdir()
    for name, text in (files | stress_files()).items():
        (root / name).write_text(text)
    (root / "strings.xyz").chmod(0o755)
    return ["ls -la", "git status && git log --oneline -5", "python3 train.py", "bash build.sh", "node build.js", "ruby task.rb",
            "make", "npm run build", "jupyter execute analysis.ipynb", "just deploy"]


def main() -> int:
    parser: argparse.ArgumentParser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("binary", type=Path, help="the release tocsin-bench binary")
    parser.add_argument("--runs", type=int, default=30)
    parser.add_argument("--budget-ms", type=float, default=BUDGET_MS)
    arguments: argparse.Namespace = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="tocsin-bench-") as folder:
        root: Path = Path(folder).resolve() / "proj"
        root.mkdir()
        commands: list[str] = write_project(root)
        request: dict[str, object] = {"cwd": str(root), "home": str(Path.home()), "tmpdir": os.environ.get("TMPDIR"),
                                      "runs": arguments.runs, "commands": commands + STRESS_COMMANDS}
        completed: subprocess.CompletedProcess[str] = subprocess.run(
            [str(arguments.binary)], input=json.dumps(request), capture_output=True, text=True, check=False)
    if completed.returncode != 0:
        print(completed.stderr, file=sys.stderr)
        return 2
    report: dict[str, object] = json.loads(completed.stdout)
    print(f"Rules load: {report['rules_load_ms']:.2f} ms")
    print(f"{'command':40} {'first':>8} {'median':>8} {'p95':>8}  level")
    over: list[str] = []
    for timing in report["timings"]:  # type: ignore[union-attr]
        stress: bool = timing["command"] in STRESS_COMMANDS
        if stress and timing["command"] == STRESS_COMMANDS[0]:
            print(f"Stress, files near {STRESS_BYTES // 1000} KB (budget {STRESS_BUDGET_MS:g} ms):")
        print(f"{timing['command']:40} {timing['first_ms']:8.2f} {timing['median_ms']:8.2f} {timing['p95_ms']:8.2f}  {timing['level']}")
        if timing["median_ms"] > (STRESS_BUDGET_MS if stress else arguments.budget_ms):
            over.append(timing["command"])
    if over:
        print(f"Over budget (median): {', '.join(over)}")
        return 1
    print(f"Typical scripts are under {arguments.budget_ms:g} ms and stress files under {STRESS_BUDGET_MS:g} ms (median).")
    return 0


if __name__ == "__main__":
    sys.exit(main())

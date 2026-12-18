# Performance

SPEC 13 sets the budget: about 0 % CPU at rest, under 60 MB of memory, no timer running while nothing happens, and the hook under about 30 ms for non-red events. Script inspection adds its own target: under 10 ms for a typical script ([script-inspection.md](script-inspection.md)).

## Results

Measured on December 18, 2026, on an Apple M5 with 10 cores and 24 GB, macOS 27.0.1, on AC power, with the Mac idle (load average about 1). Release builds of version 0.1.0-dev.

| What | Target | Measured |
| --- | --- | --- |
| CPU at rest | about 0 % | 0.22 s of CPU in 5 minutes (0.07 %), hook events included; 0.64 s in the first 3 h 11 min since launch |
| Memory at rest | under 60 MB | 41 to 44 MB (footprint, as `top` reports it) |
| Timers at rest | none | none (see below) |
| Hook, non-red events (p95) | under 30 ms | 7 to 17 ms |
| Script inspection, typical scripts (median) | under 10 ms | 0.2 to 4 ms |

### The hook

`make bench`, 100 runs per event after 3 warm-up runs, no app listening. Times are those of a whole process, launch included, as Claude Code runs it.

| Event | Median | p95 |
| --- | --- | --- |
| Bash pre, normal (`echo hello`) | 13.1 ms | 14.1 ms |
| Bash pre, yellow (background job) | 13.3 ms | 14.4 ms |
| Bash pre, script (`python3 train.py`) | 15.6 ms | 16.9 ms |
| Bash pre, subagent | 13.2 ms | 14.1 ms |
| Edit pre, in the project | 11.0 ms | 12.2 ms |
| WebSearch pre | 10.8 ms | 11.8 ms |
| Read pre, not journaled | 10.6 ms | 11.5 ms |
| Bash post | 8.2 ms | 9.2 ms |
| Bash post, failure | 8.5 ms | 9.5 ms |
| Stop, nothing pending | 6.5 ms | 7.2 ms |

The first run of a freshly built binary takes about 250 ms, while macOS checks and caches it; later runs do not. Under heavy load (load average about 10, during step 7.4) the same events took 35 to 53 ms at p95: the hook is a short process, so its time follows the machine's load.

### Script inspection

`make bench`, 30 runs per command; loading the rules takes about 4 ms once per hook run.

| Command | Median | Level |
| --- | --- | --- |
| `ls -la` | 0.18 ms | normal |
| `git status && git log --oneline -5` | 0.23 ms | normal |
| `python3 train.py` (330 lines) | 2.3 ms | normal |
| `bash build.sh` | 4.0 ms | normal |
| `node build.js` | 1.7 ms | normal |
| `ruby task.rb` | 1.2 ms | normal |
| `make` | 2.2 ms | yellow |
| `npm run build` | 0.75 ms | red |
| `jupyter execute analysis.ipynb` | 1.8 ms | normal |
| `just deploy` | 1.7 ms | normal |

Files near the 1 MB cap, with the 100 ms budget used for these measurements (the default is now 200 ms), and read whole with no budget:

| Stress file | With the budget | Read whole |
| --- | --- | --- |
| `unclosed.py` (an unclosed call repeated) | 102 ms, yellow | 125 ms |
| `calls.py` (27,000 calls) | 103 ms, yellow | 476 ms |
| `long.sh` (18,000 pipelines) | 122 ms, yellow | 734 ms |
| `strings.xyz` (unknown language) | 104 ms, yellow | 419 ms |

Ordinary Python (the `train.py` above, repeated) reads at about 5 MB per second: 18 ms for 100 KB, 93 ms for 500 KB, 132 ms for 700 KB and 174 ms for 900 KB. So 100 ms read scripts up to about 500 KB (about 14,000 lines) in full, and the default became 200 ms after this audit, which reads any ordinary script up to the 1 MB cap; past the budget the command is yellow, "not fully analyzed". `script_inspection.time_budget_ms` in the rules changes the budget.

`calls.py` first stopped at 161 ms: the analysis of the calls found in a file did not look at the clock. It now does every 64 calls. A shell script is still parsed whole before the clock is read, which costs about 20 ms per MB.

## At rest

Nothing runs on a timer while nothing happens:

- The hook events arrive on a socket (`DispatchSource` read sources).
- The hook health checks follow file events (`DispatchSource` vnode sources on `~/.claude/settings.json` and the hook binary); the self-test runs only when one of them changed.
- Journal maintenance runs at launch, when the Mac wakes and after a change of the Logs settings.
- Banner timers exist only while a banner shows, with one `Timer` for the next one to expire.
- A process started in the background is followed by a process exit source.
- The scan for Claude Code's processes every 3 seconds runs only while the Running page is visible.

## Reproduce

Close heavy apps and wait for the load average (`uptime`) to fall near 1.

```sh
make bench                                   # the hook and script inspection tables
PID=$(pgrep -x Tocsin)
ps -o time= -p $PID; sleep 300; ps -o time= -p $PID   # CPU time used in 5 idle minutes
top -l 2 -s 1 -pid $PID -stats pid,cpu,mem,th,idlew | tail -1   # CPU, memory footprint, threads
```

`make bench` exits with an error when an event or a typical script is over its target.

# Test report

## Status

This report records the 2026-12-03 run of `tests/test_worker.sh` on a computer against ordinary files under `tests/.runtime`. It does not use ADB or touch a phone. The test script replaces the worker's state/runtime inputs with temporary files. The checked-in `tests/test_results.txt` records the final run.

## Coverage

The final run passed 25 checks. The original 20 checks cover offline and non-target gates, UUID delay, stable factory levels 5 and 8, already-at-10 behavior, confirmed overrides to 5 and 8, disconnect without a zero write, reconnect initialization, missing-node recovery, failed-write pause, UUID change, duplicate service start, stale-lock recovery, disable-marker stop, verified uninstall signaling, log rotation, minimum write interval, rolling write ceiling, the single production sysfs write target, and POSIX shell syntax. Five added checks simulate disconnect before a pending write, UUID change before a pending write, the request changing to 10 before a pending write, a failed pre-write request read, and runtime/log directory creation failure during uninstall while checking the disable marker, verified worker, and unrelated canary process.

It also runs POSIX shell syntax checks on all shipped scripts. ShellCheck was not installed in the host environment. Package-root and file-mode checks are performed during packaging.

## Results

The checked-in `tests/test_results.txt` records the latest run. All 25 checks passed. ShellCheck was unavailable on the host and is reported separately because it is optional in this simulation suite.

## Limits

Mock regular files cannot reproduce kernel sysfs semantics, driver cache behavior, wireless timing, MCA persistence, or a physical base acknowledgment. Only a separate phone-side installation and hardware acceptance can validate those runtime properties. This project stops before device installation as requested.

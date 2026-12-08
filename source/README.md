# MDY-16-ES Fan Max

KernelSU module `mdy16es_fan_max` version `1.0.1`. While the identified MDY-16-ES base is online, the worker waits for the factory fan request to become stable, then requests level 10. It monitors the request during that session and restores level 10 after a confirmed change.

Before each write, the worker rereads the wireless online flag, transmitter UUID, and fan request. It proceeds only when the base remains online with the target UUID and the request still matches the value that triggered the write.

The driver exposes a requested-level cache. Its readback does not report RPM. A successful sysfs write and the driver's success message do not prove the physical fan speed. The supplied hardware evidence records a generic base acknowledgment, while the physical airflow change was reported by the user.

## Install

1. Review `SAFETY_AUDIT.md` and `TEST_REPORT.md`.
2. In KernelSU, install `dist/mdy16es_fan_max_v1.0.1.zip` as a module.
3. Reboot when KernelSU requests it.
4. Run `/data/adb/modules/mdy16es_fan_max/diagnose.sh` from a root shell to inspect status. If KernelSU exposes a different mounted module path, use the path shown for this module by KernelSU.

`SHA256SUMS.txt` contains the source-file and package digests. The v1.0.0 package is retained in `dist/` for rollback. The complete v1.0.1 source, tests, reports, and source checksum list are bundled in `source/mdy16es_fan_max_v1.0.1_source.zip`. Verify the selected package on the computer before transferring the archive.

## Diagnose and remove

The diagnostic script is read-only. It reports the module marker, verified worker PID, wireless online state, transmitter UUID, cached request level, recent module log, and recent matching MCA log entries when readable.

Disable the module in KernelSU to stop its worker. To remove it, use KernelSU's module removal flow. `uninstall.sh` first creates the module disable marker, then sends `TERM` only to a live PID whose `/proc/PID/cmdline` contains the exact `worker.sh` argument. It waits up to five seconds and does not signal any other process. Logging failures do not interrupt marker creation or verified-worker cleanup. It never changes the requested fan level. Removal leaves the last requested value to the system and base. The runtime log directory is outside the module folder, so logs are preserved after removal.

For rollback, disable or remove the module in KernelSU and reboot if the manager requests it. No original value is saved or restored.

## Runtime behavior

- Poll interval: 2 seconds.
- Initial readiness: require a valid, nonzero request value, three equal samples, and ten more seconds of stable sampling before the first write.
- Readiness timeout: 90 seconds after the target base is recognized. A timeout pauses control for that connection.
- Override detection: two equal samples of a non-10 value.
- Write limits: at least 15 seconds between attempts and at most three attempts in any rolling 60-second window.
- An unsuccessful or uncertain write pauses additional writes until the next connection session.
- No writes occur when offline, when the UUID differs, or when required reads fail.
- Disconnect or UUID change ends the session without writing zero or restoring a previous value.

The 90-second bound applies after both `online=1` and the target UUID are visible. The evidence shows that UUID discovery itself can take about 111 seconds after online becomes true, so the worker keeps waiting for the UUID without writing and does not include that discovery interval in the fan-node readiness timeout.

See `CONTROL_LOGIC.md` for state transitions and `SAFETY_AUDIT.md` for access boundaries.

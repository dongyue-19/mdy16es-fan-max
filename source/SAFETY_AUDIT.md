# Safety audit

## Sysfs access

| Access | Path | Purpose |
|---|---|---|
| Read | `/sys/class/power_supply/wireless/online` | Check wireless online state |
| Read | `/sys/devices/virtual/xm_power/wireless_master/tx_uuid` | Match the target base |
| Read | `/sys/devices/virtual/xm_power/wireless_master/wls_tx_speed` | Wait for readiness and inspect the request cache |
| Write | `/sys/devices/virtual/xm_power/wireless_master/wls_tx_speed` | Request level 10 after initialization or confirmed override |

`SYSFS_WRITE_TARGET` is assigned to the single `wls_tx_speed` path in production. The only redirection whose target is this variable is the `printf '10'` request in `worker.sh`. Immediately before that write, the worker rereads `online`, `tx_uuid`, and `wls_tx_speed`, requiring `online=1`, the target UUID, and the same valid non-10 level observed for the pending startup or override action. A failed read or changed precondition cancels the write. The test harness redirects the target to a temporary mock file.

## Process behavior

- `service.sh` starts `sh worker.sh` in the background and exits.
- One worker at a time is enforced with atomic `mkdir` of `/data/adb/mdy16es_fan_max/worker.lockdir`. Stale ownership is checked against `/proc/PID/cmdline` before lock reclamation.
- The worker checks the module's `disable` marker every two seconds and exits without changing fan state when present.
- `uninstall.sh` first attempts to write the module disable marker. Runtime-directory or log-write failures do not stop cleanup. It sends `TERM` only to the recorded, live PID whose `/proc/PID/cmdline` contains this module's exact `worker.sh` argument. It waits up to five seconds and never sends a fallback signal to unrelated processes. If no worker is verified, it clears only the stale PID record.
- No watchdog or other module/service is started, stopped, or modified.

## Frequency and failure handling

- Worker poll: every 2 seconds.
- Startup: three equal nonzero readings plus ten seconds of continued stability.
- Readiness timeout: 90 seconds once the target UUID is visible.
- Override: two consecutive identical non-10 readings.
- Write spacing: at least 15 seconds.
- Write ceiling: three attempts in a rolling 60-second window per connection session.
- A failed write, an unexpected readback, unavailable system time, or exhausted write limit pauses writes for the session. A new qualifying connection resets the session limits.
- Offline state, an unexpected UUID, or a failed prerequisite read prevents writes. Those conditions are checked again immediately before each write. The fan request must still equal the value that triggered the pending write. Disconnect handling never writes 0 or restores the prior value.

## Module isolation

The module contains no `battery_tune`, `mi_thermald`, MCA thermal-node, charging-power, battery-current, SELinux, DTBO, or device-tree control. It does not invoke `setprop`, `settings`, `service`, `am`, or `adb`. MCA records are read only on demand by `diagnose.sh`.

## Logs and cleanup

The module writes its own files under `/data/adb/mdy16es_fan_max/`. `fan_control.log` rotates at 256 KiB into three retained numbered files. The worker removes its own PID and lock on exit. Uninstall preserves the runtime logs outside the module directory when accessible and never changes the fan request. No sysfs restoration is performed.

## Evidence boundary

The supplied device evidence reports a 0–10 driver request range and two successful level-10 requests with generic acknowledgments. The driver readback is a cache, and the generic acknowledgment does not report RPM. This module can report request handling and logs, not measured fan speed.

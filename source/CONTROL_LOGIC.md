# Control logic

## Device gate

The worker reads `/sys/class/power_supply/wireless/online`, `/sys/devices/virtual/xm_power/wireless_master/tx_uuid`, and `/sys/devices/virtual/xm_power/wireless_master/wls_tx_speed`. It permits a session only while online is exactly `1` and the UUID is exactly `09.01.03.05`. Read failures and non-target identities never authorize a write.

## Session initialization

Each target connection creates a fresh session and clears its write counters. The worker waits for `wls_tx_speed` to contain a valid nonzero value. It requires three equal reads at a two-second poll interval, then waits ten additional seconds while the value remains stable. The 90-second readiness timer covers invalid, zero, or unstable fan values after the target UUID appears. A timeout logs once and pauses that session.

After readiness, an initial value other than 10 causes one write attempt. An initial value of 10 causes no write. This avoids triggering the driver's same-value cache path, which can return success without transmitting a new request.

Immediately before either startup or recovery writes, the worker rereads `online`, `tx_uuid`, and `wls_tx_speed`. The write proceeds only if `online` is still `1`, the UUID is still `09.01.03.05`, and the readable fan request is still the same valid non-10 value that triggered the attempt. A failed read or changed value cancels that attempt.

## Monitoring and recovery

The worker samples every two seconds. A non-10 value must appear in two consecutive samples before recovery is attempted. Recovery attempts are separated by at least 15 seconds and limited to three attempts in a rolling 60-second window. If the cap is reached, the session pauses. These limits allow recovery from a confirmed system override while bounding repeated commands.

After a write, the worker records the shell status and reads the requested-level cache once. A failed write or readback other than 10 is treated as uncertain and pauses further writes for that session. Success plus cache readback is logged as a request-cache result. It does not establish a base acknowledgment or physical RPM. The driver may update its cache before sending, and equal-value writes may skip transmission, so the worker never repeats an uncertain same-value request.

The worker does not scan MCA logs. `diagnose.sh` performs an on-demand, read-only search of recent MCA files.

## Disconnect and module lifecycle

Offline state or a non-target UUID ends the current session and resets its retry window. It does not write zero or restore an earlier level. A later target connection starts a fresh initialization sequence.

`service.sh` exits after launching a background worker. `worker.sh` acquires an atomic directory lock, publishes a PID, and checks the module disable marker on each loop. A duplicate starter refuses to run while a verified owner holds the lock. A stale lock is reclaimed only after checking the PID and command line. The worker removes only its own PID and lock on exit.

`uninstall.sh` first attempts to create the module disable marker. Runtime-directory or log failures do not interrupt cleanup. It verifies the PID and `/proc/PID/cmdline` before sending `TERM`. It does not signal any other process and does not write to sysfs.

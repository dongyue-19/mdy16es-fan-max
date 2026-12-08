#!/system/bin/sh

MODDIR=${0%/*}
[ "$MODDIR" = "$0" ] && MODDIR=.
. "$MODDIR/common.sh"

printf '%s\n' 'MDY-16-ES Fan Max diagnostic (read-only)'
printf 'Module disable marker: '
if [ -f "$MODULE_DISABLE_FILE" ]; then
    printf '%s\n' present
else
    printf '%s\n' absent
fi

worker_pid=$(read_node "$PID_FILE")
printf 'Recorded worker PID: %s\n' "${worker_pid:-unavailable}"
if process_matches_script "$worker_pid" "$MODDIR/worker.sh"; then
    printf '%s\n' 'Worker process: verified running'
else
    printf '%s\n' 'Worker process: not verified running'
fi

printf 'Wireless online: '
if online_value=$(read_node "$SYSFS_ONLINE"); then
    printf '%s\n' "$online_value"
else
    printf '%s\n' unavailable
fi

printf 'Transmitter UUID: '
if uuid_value=$(read_node "$SYSFS_UUID"); then
    printf '%s\n' "$uuid_value"
else
    printf '%s\n' unavailable
fi

printf 'Fan request/cache: '
if speed_value=$(read_node "$SYSFS_SPEED"); then
    printf '%s\n' "$speed_value"
else
    printf '%s\n' unavailable
fi

printf '%s\n' 'Recent control log:'
if [ -r "$LOG_FILE" ]; then
    tail -n 30 "$LOG_FILE"
else
    printf '%s\n' unavailable
fi

printf '%s\n' 'Recent MCA fan records:'
if [ -d "$MCA_LOG_DIR" ]; then
    find "$MCA_LOG_DIR" -type f -name 'mca_log_*.log' -mmin -1440 -print 2>/dev/null |
        sort -r | head -n 8 |
        while IFS= read -r mca_file; do
            [ -n "$mca_file" ] || continue
            grep -E 'set fan speed|0x38 63|RX_INT_TRANSPARENT_(SUCCESS|FAIL)' "$mca_file" 2>/dev/null |
                tail -n 40
        done
else
    printf '%s\n' unavailable
fi

exit 0

#!/system/bin/sh

MODDIR=${0%/*}
[ "$MODDIR" = "$0" ] && MODDIR=.
. "$MODDIR/common.sh"

ensure_runtime_dir || exit 1

existing_pid=$(read_node "$PID_FILE")
if process_matches_script "$existing_pid" "$MODDIR/worker.sh"; then
    log_event "service entry found existing worker pid=$existing_pid"
    exit 0
fi

# KernelSU runs service.sh in its non-blocking late_start stage. The worker is
# detached immediately so this entry script cannot delay other boot services.
sh "$MODDIR/worker.sh" </dev/null >/dev/null 2>&1 &
started_pid=$!
log_event "service entry launched worker candidate pid=$started_pid"
exit 0

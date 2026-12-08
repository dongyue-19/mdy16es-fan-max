#!/system/bin/sh

MODDIR=${0%/*}
[ "$MODDIR" = "$0" ] && MODDIR=.
. "$MODDIR/common.sh"

if : > "$MODULE_DISABLE_FILE" 2>/dev/null; then
    log_event "uninstall set disable marker to prevent worker restart" || :
else
    log_event "uninstall could not set disable marker" || :
fi

worker_pid=$(read_node "$PID_FILE")
if process_matches_script "$worker_pid" "$MODDIR/worker.sh"; then
    log_event "uninstall waiting for verified worker pid=$worker_pid to honor disable marker" || :
    wait_count=0
    while process_matches_script "$worker_pid" "$MODDIR/worker.sh" && [ "$wait_count" -lt 3 ]; do
        sleep 1
        wait_count=$((wait_count + 1))
    done

    if process_matches_script "$worker_pid" "$MODDIR/worker.sh"; then
        if process_matches_script "$worker_pid" "$MODDIR/worker.sh" && kill -TERM "$worker_pid" 2>/dev/null; then
            log_event "uninstall sent TERM to verified worker pid=$worker_pid" || :
            wait_count=0
            while process_matches_script "$worker_pid" "$MODDIR/worker.sh" && [ "$wait_count" -lt "$UNINSTALL_WAIT_SECONDS" ]; do
                sleep 1
                wait_count=$((wait_count + 1))
            done
        fi
    fi

    if process_matches_script "$worker_pid" "$MODDIR/worker.sh"; then
        log_event "verified worker pid=$worker_pid remains after disable and TERM; no other process will be signaled" || :
    else
        log_event "verified worker pid=$worker_pid stopped" || :
    fi
else
    rm -f "$PID_FILE"
    log_event "uninstall found no verified worker; removed stale PID record without signaling a process" || :
fi

exit 0

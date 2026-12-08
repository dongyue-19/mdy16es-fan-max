#!/system/bin/sh

MODDIR=${0%/*}
[ "$MODDIR" = "$0" ] && MODDIR=.
. "$MODDIR/common.sh"

cleanup_worker() {
    trap '' HUP INT TERM
    current_pid=$(read_node "$PID_FILE")
    if [ "$current_pid" = "$$" ]; then
        rm -f "$PID_FILE"
        log_event "worker stopped pid=$$"
    fi
    release_worker_lock
}

trap cleanup_worker 0
trap 'exit 0' HUP INT TERM

ensure_runtime_dir || exit 1
acquire_worker_lock
lock_status=$?
if [ "$lock_status" -ne 0 ]; then
    existing_pid=$(read_node "$PID_FILE")
    if process_matches_script "$existing_pid" "$MODDIR/worker.sh"; then
        log_event "duplicate worker refused; active pid=$existing_pid"
    else
        log_event "worker lock could not be acquired after stale-owner checks; refusing second worker"
    fi
    exit 0
fi

pid_temp=$PID_FILE.$$
if ! printf '%s\n' "$$" > "$pid_temp" || ! mv -f "$pid_temp" "$PID_FILE"; then
    rm -f "$pid_temp"
    log_event "worker could not publish PID; stopping safely"
    exit 1
fi

if [ -e "$MODULE_DISABLE_FILE" ]; then
    log_event "module is disabled; worker exits before monitoring"
    exit 0
fi

log_event "worker started pid=$$; poll=${POLL_SECONDS}s; only fan request node may be written"

session_active=0
session_ready=0
session_paused=0
ready_elapsed=0
stable_value=
stable_count=0
settle_remaining=0
speed_candidate=
speed_candidate_count=0
write1=0
write2=0
write3=0
write_attempts=0
last_gate_state=
last_wait_event=
last_throttle_event=

valid_speed() {
    case "$1" in
        0|1|2|3|4|5|6|7|8|9|10) return 0 ;;
        *) return 1 ;;
    esac
}

valid_nonzero_speed() {
    case "$1" in
        1|2|3|4|5|6|7|8|9|10) return 0 ;;
        *) return 1 ;;
    esac
}

reset_session() {
    session_active=0
    session_ready=0
    session_paused=0
    ready_elapsed=0
    stable_value=
    stable_count=0
    settle_remaining=0
    speed_candidate=
    speed_candidate_count=0
    write1=0
    write2=0
    write3=0
    write_attempts=0
    last_wait_event=
    last_throttle_event=
}

prune_write_window() {
    while [ "$write1" -gt 0 ]; do
        write_age=$((current_epoch - write1))
        [ "$write_age" -ge "$WRITE_WINDOW_SECONDS" ] || break
        write1=$write2
        write2=$write3
        write3=0
    done
}

check_write_preconditions() {
    preflight_online=$(read_node "$SYSFS_ONLINE")
    if [ "$?" -ne 0 ] || [ "$preflight_online" != 1 ]; then
        log_event "write canceled; wireless online precondition failed"
        return 1
    fi

    preflight_uuid=$(read_node "$SYSFS_UUID")
    if [ "$?" -ne 0 ] || [ "$preflight_uuid" != "$TARGET_UUID" ]; then
        log_event "write canceled; transmitter UUID precondition failed"
        return 1
    fi

    preflight_speed=$(read_node "$SYSFS_SPEED")
    if [ "$?" -ne 0 ]; then
        log_event "write canceled; fan request could not be re-read"
        return 1
    fi

    case "$write_reason" in
        startup)
            if ! valid_nonzero_speed "$preflight_speed" ||
                [ "$preflight_speed" != "$observed_speed" ]; then
                log_event "write canceled; fan request no longer matches startup precondition"
                return 1
            fi
            ;;
        override)
            if ! valid_speed "$preflight_speed" ||
                [ "$preflight_speed" = 10 ] ||
                [ "$preflight_speed" != "$observed_speed" ]; then
                log_event "write canceled; fan request no longer matches override precondition"
                return 1
            fi
            ;;
        *)
            log_event "write canceled; reason is not eligible for a fan request"
            return 1
            ;;
    esac

    return 0
}

attempt_write() {
    write_reason=$1
    observed_speed=$2
    current_epoch=$(get_epoch_seconds)
    case "$current_epoch" in
        ''|*[!0-9]*)
            session_paused=1
            log_event "write paused; system clock value is unavailable"
            return 1
            ;;
    esac

    prune_write_window
    if [ "$write3" -gt 0 ]; then
        session_paused=1
        log_event "write paused; reached $MAX_WRITES_PER_WINDOW writes in ${WRITE_WINDOW_SECONDS}s"
        return 1
    fi

    if [ "$write1" -gt 0 ]; then
        last_write_age=$((current_epoch - write3))
        [ "$write3" -gt 0 ] || last_write_age=$((current_epoch - write2))
        [ "$write2" -gt 0 ] || last_write_age=$((current_epoch - write1))
        if [ "$last_write_age" -lt "$MIN_WRITE_INTERVAL" ]; then
            throttle_event="min-interval:$write_reason"
            if [ "$last_throttle_event" != "$throttle_event" ]; then
                log_event "write deferred; minimum interval ${MIN_WRITE_INTERVAL}s has not elapsed"
                last_throttle_event=$throttle_event
            fi
            return 1
        fi
    fi

    next_write1=$write1
    next_write2=$write2
    next_write3=$write3
    if [ "$next_write1" -eq 0 ]; then
        next_write1=$current_epoch
    elif [ "$next_write2" -eq 0 ]; then
        next_write2=$current_epoch
    else
        next_write3=$current_epoch
    fi

    next_write_attempts=$((write_attempts + 1))
    check_write_preconditions || return 1

    if printf '10' > "$SYSFS_WRITE_TARGET" 2>/dev/null; then
        write_status=0
    else
        write_status=$?
    fi

    write1=$next_write1
    write2=$next_write2
    write3=$next_write3
    write_attempts=$next_write_attempts
    log_event "WRITE attempt=$write_attempts epoch=$current_epoch reason=$write_reason observed=$observed_speed target=10"

    readback_speed=$(read_node "$SYSFS_SPEED")
    if [ "$write_status" -eq 0 ] && [ "$readback_speed" = 10 ]; then
        log_event "write command returned success; request cache readback=10; base ACK is not verified by this worker"
        last_throttle_event=
        return 0
    fi

    session_paused=1
    log_event "write result uncertain; command_status=$write_status readback=${readback_speed:-unavailable}; automatic writes paused for this session"
    return 1
}

while :; do
    if [ -f "$MODULE_DISABLE_FILE" ]; then
        log_event "module disable marker detected; worker stops without changing fan speed"
        exit 0
    fi

    online_value=$(read_node "$SYSFS_ONLINE")
    if [ "$?" -ne 0 ] || { [ "$online_value" != 0 ] && [ "$online_value" != 1 ]; }; then
        if [ "$last_wait_event" != online-read ]; then
            log_event "online node is unreadable or invalid; no write"
            last_wait_event=online-read
        fi
        speed_candidate=
        speed_candidate_count=0
        sleep "$POLL_SECONDS"
        continue
    fi

    if [ "$online_value" = 0 ]; then
        if [ "$session_active" -eq 1 ]; then
            log_event "wireless offline; session ended without writing fan speed 0"
        fi
        reset_session
        last_gate_state=offline
        sleep "$POLL_SECONDS"
        continue
    fi

    uuid_value=$(read_node "$SYSFS_UUID")
    if [ "$?" -ne 0 ] || [ -z "$uuid_value" ]; then
        if [ "$last_wait_event" != uuid-read ]; then
            log_event "UUID node is unreadable; no write"
            last_wait_event=uuid-read
        fi
        speed_candidate=
        speed_candidate_count=0
        sleep "$POLL_SECONDS"
        continue
    fi

    if [ "$uuid_value" != "$TARGET_UUID" ]; then
        if [ "$session_active" -eq 1 ]; then
            log_event "UUID changed to $uuid_value; target session ended without writing"
        elif [ "$last_gate_state" != "uuid:$uuid_value" ]; then
            log_event "wireless online with non-target UUID=$uuid_value; monitoring only"
        fi
        reset_session
        last_gate_state="uuid:$uuid_value"
        sleep "$POLL_SECONDS"
        continue
    fi

    if [ "$session_active" -eq 0 ]; then
        reset_session
        session_active=1
        last_gate_state=target
        log_event "target base detected online=1 uuid=$TARGET_UUID; waiting for factory speed initialization"
    fi

    speed_value=$(read_node "$SYSFS_SPEED")
    if [ "$?" -ne 0 ] || ! valid_speed "$speed_value"; then
        ready_elapsed=$((ready_elapsed + 1))
        stable_value=
        stable_count=0
        settle_remaining=0
        speed_candidate=
        speed_candidate_count=0
        if [ "$session_ready" -eq 0 ] && [ "$session_paused" -eq 0 ]; then
            if [ "$last_wait_event" != speed-read ]; then
                log_event "fan request node is unreadable or invalid; waiting without writing"
                last_wait_event=speed-read
            fi
            if [ "$ready_elapsed" -ge "$READY_TIMEOUT_SAMPLES" ]; then
                session_paused=1
                log_event "fan request node did not become valid within $((READY_TIMEOUT_SAMPLES * POLL_SECONDS))s; session paused"
            fi
        fi
        sleep "$POLL_SECONDS"
        continue
    fi

    if [ "$session_paused" -eq 1 ]; then
        sleep "$POLL_SECONDS"
        continue
    fi

    if [ "$session_ready" -eq 0 ]; then
        ready_elapsed=$((ready_elapsed + 1))
        if ! valid_nonzero_speed "$speed_value"; then
            stable_value=
            stable_count=0
            settle_remaining=0
            if [ "$last_wait_event" != speed-zero ]; then
                log_event "fan request node is 0; waiting for a valid nonzero factory value"
                last_wait_event=speed-zero
            fi
        elif [ "$speed_value" != "$stable_value" ]; then
            last_wait_event=
            stable_value=$speed_value
            stable_count=1
            settle_remaining=0
        else
            last_wait_event=
            stable_count=$((stable_count + 1))
            if [ "$stable_count" -ge "$STABLE_READS" ]; then
                if [ "$settle_remaining" -eq 0 ]; then
                    settle_remaining=$STARTUP_SETTLE_SAMPLES
                else
                    settle_remaining=$((settle_remaining - 1))
                    if [ "$settle_remaining" -le 0 ]; then
                        session_ready=1
                        log_event "factory initialization considered stable; initial request=$speed_value samples=$STABLE_READS"
                        if [ "$speed_value" = 10 ]; then
                            log_event "request is already 10; no duplicate write; base ACK remains unverified"
                        else
                            attempt_write startup "$speed_value"
                        fi
                    fi
                fi
            fi
        fi

        if [ "$session_ready" -eq 0 ] && [ "$ready_elapsed" -ge "$READY_TIMEOUT_SAMPLES" ]; then
            session_paused=1
            log_event "factory fan initialization did not stabilize within $((READY_TIMEOUT_SAMPLES * POLL_SECONDS))s; session paused"
        fi
        sleep "$POLL_SECONDS"
        continue
    fi

    if [ "$speed_value" = 10 ]; then
        speed_candidate=
        speed_candidate_count=0
        last_throttle_event=
    elif [ "$speed_value" != "$speed_candidate" ]; then
        speed_candidate=$speed_value
        speed_candidate_count=1
        log_event "fan request changed to $speed_value; confirming before recovery"
    else
        speed_candidate_count=$((speed_candidate_count + 1))
        if [ "$speed_candidate_count" -ge 2 ]; then
            log_event "system override confirmed speed=$speed_value; restoring request 10"
            attempt_write override "$speed_value"
            speed_candidate_count=0
        fi
    fi

    sleep "$POLL_SECONDS"
done

#!/system/bin/sh

TARGET_UUID=09.01.03.05
SYSFS_ONLINE=/sys/class/power_supply/wireless/online
SYSFS_UUID=/sys/devices/virtual/xm_power/wireless_master/tx_uuid
SYSFS_SPEED=/sys/devices/virtual/xm_power/wireless_master/wls_tx_speed
SYSFS_WRITE_TARGET=$SYSFS_SPEED
MCA_LOG_DIR=/data/vendor/bsplog/charge/charge_logger/mca_log

if [ "${FAN_TEST_MODE:-0}" = 1 ]; then
    : "${FAN_TEST_SYSFS_ROOT:?FAN_TEST_SYSFS_ROOT is required in test mode}"
    : "${FAN_TEST_RUNTIME_DIR:?FAN_TEST_RUNTIME_DIR is required in test mode}"
    SYSFS_ONLINE=$FAN_TEST_SYSFS_ROOT/online
    SYSFS_UUID=$FAN_TEST_SYSFS_ROOT/tx_uuid
    SYSFS_SPEED=$FAN_TEST_SYSFS_ROOT/wls_tx_speed
    SYSFS_WRITE_TARGET=${FAN_TEST_WRITE_PATH:-$SYSFS_SPEED}
    RUNTIME_DIR=$FAN_TEST_RUNTIME_DIR
    MODULE_DISABLE_FILE=${FAN_TEST_DISABLE_FILE:-${MODDIR:-.}/disable}
    MCA_LOG_DIR=${FAN_TEST_MCA_DIR:-$FAN_TEST_RUNTIME_DIR/mca}
    POLL_SECONDS=${FAN_TEST_POLL_SECONDS:-1}
    STABLE_READS=${FAN_TEST_STABLE_READS:-2}
    STARTUP_SETTLE_SAMPLES=${FAN_TEST_STARTUP_SETTLE_SAMPLES:-1}
    READY_TIMEOUT_SAMPLES=${FAN_TEST_READY_TIMEOUT_SAMPLES:-12}
    MIN_WRITE_INTERVAL=${FAN_TEST_MIN_WRITE_INTERVAL:-2}
    WRITE_WINDOW_SECONDS=${FAN_TEST_WRITE_WINDOW_SECONDS:-10}
    MAX_WRITES_PER_WINDOW=${FAN_TEST_MAX_WRITES_PER_WINDOW:-3}
    UNINSTALL_WAIT_SECONDS=${FAN_TEST_UNINSTALL_WAIT_SECONDS:-2}
else
    RUNTIME_DIR=/data/adb/mdy16es_fan_max
    MODULE_DISABLE_FILE=${MODDIR:-.}/disable
    POLL_SECONDS=2
    STABLE_READS=3
    STARTUP_SETTLE_SAMPLES=5
    READY_TIMEOUT_SAMPLES=45
    MIN_WRITE_INTERVAL=15
    WRITE_WINDOW_SECONDS=60
    MAX_WRITES_PER_WINDOW=3
    UNINSTALL_WAIT_SECONDS=5
fi

LOCK_DIR=$RUNTIME_DIR/worker.lockdir
PID_FILE=$RUNTIME_DIR/worker.pid
LOG_FILE=$RUNTIME_DIR/fan_control.log
MAX_LOG_BYTES=262144

ensure_runtime_dir() {
    mkdir -p "$RUNTIME_DIR" 2>/dev/null
}

log_event() {
    ensure_runtime_dir || return 1

    log_time=$(date '+%Y-%m-%d %H:%M:%S%z' 2>/dev/null)
    [ -n "$log_time" ] || log_time=unknown-time

    if [ -f "$LOG_FILE" ]; then
        log_size=$(wc -c < "$LOG_FILE" 2>/dev/null)
        case "$log_size" in
            ''|*[!0-9]*) log_size=0 ;;
        esac
        if [ "$log_size" -ge "$MAX_LOG_BYTES" ]; then
            rm -f "$LOG_FILE.3"
            [ ! -f "$LOG_FILE.2" ] || mv -f "$LOG_FILE.2" "$LOG_FILE.3"
            [ ! -f "$LOG_FILE.1" ] || mv -f "$LOG_FILE.1" "$LOG_FILE.2"
            mv -f "$LOG_FILE" "$LOG_FILE.1"
        fi
    fi

    printf '%s %s\n' "$log_time" "$*" >> "$LOG_FILE"
}

read_node() {
    [ -r "$1" ] || return 1
    cat "$1" 2>/dev/null
}

valid_pid() {
    case "$1" in
        ''|*[!0-9]*) return 1 ;;
        0) return 1 ;;
        *) return 0 ;;
    esac
}

process_matches_script() {
    process_pid=$1
    expected_script=$2
    valid_pid "$process_pid" || return 1
    kill -0 "$process_pid" 2>/dev/null || return 1
    [ -r "/proc/$process_pid/cmdline" ] || return 1
    [ -r "/proc/$process_pid/stat" ] || return 1

    process_state=$(sed 's/^.*) //' "/proc/$process_pid/stat" 2>/dev/null | cut -d ' ' -f 1)
    case "$process_state" in
        Z|X) return 1 ;;
        '') return 1 ;;
    esac

    tr '\000' '\n' < "/proc/$process_pid/cmdline" 2>/dev/null |
        grep -F -x "$expected_script" >/dev/null 2>&1
}

get_epoch_seconds() {
    if [ "${FAN_TEST_MODE:-0}" = 1 ] && [ -n "${FAN_TEST_CLOCK_FILE:-}" ]; then
        read_node "$FAN_TEST_CLOCK_FILE"
    else
        date +%s 2>/dev/null
    fi
}

acquire_worker_lock() {
    lock_attempt=0
    while [ "$lock_attempt" -lt 4 ]; do
        if mkdir "$LOCK_DIR" 2>/dev/null; then
            if ! printf '%s\n' "$$" > "$LOCK_DIR/pid"; then
                rmdir "$LOCK_DIR" 2>/dev/null
                return 1
            fi
            return 0
        fi

        lock_owner=$(read_node "$LOCK_DIR/pid")
        if process_matches_script "$lock_owner" "${MODDIR:-.}/worker.sh"; then
            return 2
        fi

        # Give a new owner a short window to publish its PID before treating
        # an empty or obsolete lock directory as stale.
        sleep 1
        lock_owner=$(read_node "$LOCK_DIR/pid")
        if process_matches_script "$lock_owner" "${MODDIR:-.}/worker.sh"; then
            return 2
        fi

        stale_lock=$LOCK_DIR.stale.$$
        if mv "$LOCK_DIR" "$stale_lock" 2>/dev/null; then
            rm -f "$stale_lock/pid"
            rmdir "$stale_lock" 2>/dev/null
        fi
        lock_attempt=$((lock_attempt + 1))
    done

    return 1
}

release_worker_lock() {
    lock_owner=$(read_node "$LOCK_DIR/pid")
    if [ "$lock_owner" = "$$" ]; then
        rm -f "$LOCK_DIR/pid"
        rmdir "$LOCK_DIR" 2>/dev/null
    fi
}


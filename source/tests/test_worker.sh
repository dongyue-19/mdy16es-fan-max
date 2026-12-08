#!/bin/sh

set -u

TEST_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
MODULE_DIR=$(CDPATH= cd -- "$TEST_DIR/.." && pwd)
TEST_ROOT=$TEST_DIR/.runtime
PASS_COUNT=0
FAIL_COUNT=0
CURRENT_CASE=
WORKER_PID=

real_sleep() {
    /bin/sleep "$1"
}

fail_case() {
    printf 'FAIL %s: %s\n' "$CURRENT_CASE" "$*"
    FAIL_COUNT=$((FAIL_COUNT + 1))
    stop_worker
    exit 1
}

pass_case() {
    printf 'PASS %s\n' "$CURRENT_CASE"
    PASS_COUNT=$((PASS_COUNT + 1))
}

stop_worker() {
    if [ -n "$WORKER_PID" ]; then
        if kill -0 "$WORKER_PID" 2>/dev/null; then
            kill -TERM "$WORKER_PID" 2>/dev/null || :
            wait "$WORKER_PID" 2>/dev/null || :
        fi
        WORKER_PID=
    fi
}

reset_case() {
    stop_worker
    CURRENT_CASE=$1
    CASE_DIR=$TEST_ROOT/$CURRENT_CASE
    rm -rf "$CASE_DIR"
    mkdir -p "$CASE_DIR/runtime" "$CASE_DIR/mock/mca"
    mkdir -p "$CASE_DIR/bin"
    printf '0\n' > "$CASE_DIR/clock"
    : > "$CASE_DIR/online"
    : > "$CASE_DIR/tx_uuid"
    : > "$CASE_DIR/wls_tx_speed"
    : > "$CASE_DIR/write_target"
    rm -f "$CASE_DIR/disable"
    export FAN_TEST_MODE=1
    export FAN_TEST_SYSFS_ROOT=$CASE_DIR/mock
    export FAN_TEST_RUNTIME_DIR=$CASE_DIR/runtime
    export FAN_TEST_DISABLE_FILE=$CASE_DIR/disable
    export FAN_TEST_CLOCK_FILE=$CASE_DIR/clock
    export FAN_TEST_MCA_DIR=$CASE_DIR/mock/mca
    export FAN_TEST_POLL_SECONDS=1
    export FAN_TEST_STABLE_READS=2
    export FAN_TEST_STARTUP_SETTLE_SAMPLES=1
    export FAN_TEST_READY_TIMEOUT_SAMPLES=10000
    export FAN_TEST_MIN_WRITE_INTERVAL=3
    export FAN_TEST_WRITE_WINDOW_SECONDS=60
    export FAN_TEST_MAX_WRITES_PER_WINDOW=3
    export FAN_TEST_UNINSTALL_WAIT_SECONDS=2
    unset FAN_TEST_WRITE_PATH
    FAN_TEST_PREWRITE_MUTATION=
    FAN_TEST_FAIL_RUNTIME_MKDIR=0
    export FAN_TEST_PREWRITE_MUTATION FAN_TEST_FAIL_RUNTIME_MKDIR
    export FAN_TEST_PREWRITE_MUTATED_FILE=$CASE_DIR/prewrite_mutated
    PATH=$CASE_DIR/bin:$PATH
    export PATH
    cat > "$CASE_DIR/bin/sleep" <<'SLEEP_EOF'
#!/bin/sh
clock_file=${FAN_TEST_CLOCK_FILE:?}
clock_value=$(cat "$clock_file" 2>/dev/null)
case "$clock_value" in
    ''|*[!0-9]*) clock_value=0 ;;
esac
sleep_amount=${1:-1}
case "$sleep_amount" in
    ''|*[!0-9]*) sleep_amount=1 ;;
esac
printf '%s\n' "$((clock_value + sleep_amount))" > "$clock_file"
/bin/sleep 0.005
SLEEP_EOF
    chmod +x "$CASE_DIR/bin/sleep"
    /bin/cat > "$CASE_DIR/bin/cat" <<'CAT_EOF'
#!/bin/sh
if [ -n "$FAN_TEST_PREWRITE_MUTATION" ] &&
    [ ! -e "$FAN_TEST_PREWRITE_MUTATED_FILE" ] &&
    [ -f "$FAN_TEST_RUNTIME_DIR/fan_control.log" ] &&
    /bin/grep -F 'factory initialization considered stable' \
        "$FAN_TEST_RUNTIME_DIR/fan_control.log" >/dev/null 2>&1; then
    case "$FAN_TEST_PREWRITE_MUTATION" in
        offline)
            if [ "$1" = "$FAN_TEST_SYSFS_ROOT/online" ]; then
                : > "$FAN_TEST_PREWRITE_MUTATED_FILE"
                printf '0\n' > "$FAN_TEST_SYSFS_ROOT/online"
            fi
            ;;
        uuid)
            if [ "$1" = "$FAN_TEST_SYSFS_ROOT/online" ]; then
                : > "$FAN_TEST_PREWRITE_MUTATED_FILE"
                printf '22.33.44.55\n' > "$FAN_TEST_SYSFS_ROOT/tx_uuid"
            fi
            ;;
        speed10)
            if [ "$1" = "$FAN_TEST_SYSFS_ROOT/wls_tx_speed" ]; then
                : > "$FAN_TEST_PREWRITE_MUTATED_FILE"
                printf '10\n' > "$FAN_TEST_SYSFS_ROOT/wls_tx_speed"
            fi
            ;;
        speed_unreadable)
            if [ "$1" = "$FAN_TEST_SYSFS_ROOT/wls_tx_speed" ]; then
                : > "$FAN_TEST_PREWRITE_MUTATED_FILE"
                rm -f "$FAN_TEST_SYSFS_ROOT/wls_tx_speed"
            fi
            ;;
    esac
fi
exec /bin/cat "$@"
CAT_EOF
    /bin/cat > "$CASE_DIR/bin/mkdir" <<'MKDIR_EOF'
#!/bin/sh
if [ "$FAN_TEST_FAIL_RUNTIME_MKDIR" = 1 ]; then
    for mkdir_argument do
        if [ "$mkdir_argument" = "$FAN_TEST_RUNTIME_DIR" ]; then
            exit 1
        fi
    done
fi
exec /bin/mkdir "$@"
MKDIR_EOF
    chmod +x "$CASE_DIR/bin/cat" "$CASE_DIR/bin/mkdir"
}

wait_for_log() {
    expected=$1
    attempts=0
    while [ "$attempts" -lt 150 ]; do
        if [ -f "$CASE_DIR/runtime/fan_control.log" ] &&
            grep -F "$expected" "$CASE_DIR/runtime/fan_control.log" >/dev/null 2>&1; then
            return 0
        fi
        attempts=$((attempts + 1))
        real_sleep 0.02
    done
    return 1
}

start_worker() {
    sh "$MODULE_DIR/worker.sh" >/dev/null 2>&1 &
    WORKER_PID=$!
    wait_for_log 'worker started'
}

start_service() {
    sh "$MODULE_DIR/service.sh" >/dev/null 2>&1 &
    service_pid=$!
    wait "$service_pid" 2>/dev/null || :
    wait_for_log 'worker started'
    WORKER_PID=$(cat "$CASE_DIR/runtime/worker.pid")
}

write_count() {
    if [ -f "$CASE_DIR/runtime/fan_control.log" ]; then
        grep -c 'WRITE attempt=' "$CASE_DIR/runtime/fan_control.log" 2>/dev/null || printf '0\n'
    else
        printf '0\n'
    fi
}

wait_for_write_count() {
    expected_count=$1
    attempts=0
    while [ "$attempts" -lt 150 ]; do
        actual_count=$(write_count | tail -n 1)
        [ "$actual_count" -ge "$expected_count" ] && return 0
        attempts=$((attempts + 1))
        real_sleep 0.02
    done
    return 1
}

wait_for_session() {
    wait_for_log 'factory initialization considered stable'
}

assert_no_write() {
    [ "$(write_count | tail -n 1)" -eq 0 ] || fail_case 'unexpected sysfs write'
}

assert_one_write() {
    [ "$(write_count | tail -n 1)" -eq 1 ] || fail_case "expected one write, observed $(write_count | tail -n 1)"
}

run_factory_case() {
    level=$1
    reset_case "factory_$level"
    printf '1\n' > "$CASE_DIR/mock/online"
    printf '%s\n' "$TARGET_UUID" > "$CASE_DIR/mock/tx_uuid"
    printf '%s\n' "$level" > "$CASE_DIR/mock/wls_tx_speed"
    start_worker || fail_case 'worker did not start'
    wait_for_write_count 1 || fail_case 'startup write did not occur'
    [ "$(cat "$CASE_DIR/mock/wls_tx_speed")" = 10 ] || fail_case 'request did not become 10'
    assert_one_write || return 1
    pass_case
}

TARGET_UUID=09.01.03.05
rm -rf "$TEST_ROOT"
mkdir -p "$TEST_ROOT"
trap stop_worker 0

# Offline and non-target-device gates.
reset_case offline
printf '0\n' > "$CASE_DIR/mock/online"
printf '%s\n' "$TARGET_UUID" > "$CASE_DIR/mock/tx_uuid"
printf '5\n' > "$CASE_DIR/mock/wls_tx_speed"
start_worker || fail_case 'worker did not start'
assert_no_write && pass_case

reset_case other_base
printf '1\n' > "$CASE_DIR/mock/online"
printf '11.22.33.44\n' > "$CASE_DIR/mock/tx_uuid"
printf '5\n' > "$CASE_DIR/mock/wls_tx_speed"
start_worker || fail_case 'worker did not start'
wait_for_log 'non-target UUID=11.22.33.44' || fail_case 'other base was not identified'
assert_no_write && pass_case

# UUID may lag online. The worker must wait and then initialize after matching.
reset_case uuid_delay
printf '1\n' > "$CASE_DIR/mock/online"
printf '00.00.00.00\n' > "$CASE_DIR/mock/tx_uuid"
printf '0\n' > "$CASE_DIR/mock/wls_tx_speed"
start_worker || fail_case 'worker did not start'
wait_for_log 'non-target UUID=00.00.00.00' || fail_case 'UUID wait was not recorded'
assert_no_write || exit 1
printf '%s\n' "$TARGET_UUID" > "$CASE_DIR/mock/tx_uuid"
wait_for_log 'target base detected' || fail_case 'target UUID was not accepted'
printf '5\n' > "$CASE_DIR/mock/wls_tx_speed"
wait_for_write_count 1 || fail_case 'write did not follow UUID readiness'
[ "$(cat "$CASE_DIR/mock/wls_tx_speed")" = 10 ] || fail_case 'UUID-delay session did not set 10'
pass_case

run_factory_case 5 || exit 1
run_factory_case 8 || exit 1

# Already at 10 is a no-op, including no same-value retry.
reset_case already_10
printf '1\n' > "$CASE_DIR/mock/online"
printf '%s\n' "$TARGET_UUID" > "$CASE_DIR/mock/tx_uuid"
printf '10\n' > "$CASE_DIR/mock/wls_tx_speed"
start_worker || fail_case 'worker did not start'
wait_for_session || fail_case 'level 10 did not become ready'
assert_no_write && pass_case

# Confirmed overrides to both representative factory levels.
for level in 5 8; do
    reset_case "override_$level"
    printf '1\n' > "$CASE_DIR/mock/online"
    printf '%s\n' "$TARGET_UUID" > "$CASE_DIR/mock/tx_uuid"
    printf '10\n' > "$CASE_DIR/mock/wls_tx_speed"
    start_worker || fail_case 'worker did not start'
    wait_for_session || fail_case 'initial level 10 did not become ready'
    printf '%s\n' "$level" > "$CASE_DIR/mock/wls_tx_speed"
    wait_for_write_count 1 || fail_case 'confirmed override was not restored'
    [ "$(cat "$CASE_DIR/mock/wls_tx_speed")" = 10 ] || fail_case 'override did not restore 10'
    assert_one_write || exit 1
    pass_case
done

# Disconnect must not write 0; a later qualifying connection is a new session.
reset_case disconnect_reconnect
printf '1\n' > "$CASE_DIR/mock/online"
printf '%s\n' "$TARGET_UUID" > "$CASE_DIR/mock/tx_uuid"
printf '5\n' > "$CASE_DIR/mock/wls_tx_speed"
start_worker || fail_case 'worker did not start'
wait_for_write_count 1 || fail_case 'initial write did not occur'
printf '0\n' > "$CASE_DIR/mock/online"
wait_for_log 'wireless offline; session ended' || fail_case 'disconnect was not observed'
[ "$(cat "$CASE_DIR/mock/wls_tx_speed")" = 10 ] || fail_case 'disconnect altered request value'
assert_one_write || exit 1
printf '1\n' > "$CASE_DIR/mock/online"
printf '5\n' > "$CASE_DIR/mock/wls_tx_speed"
wait_for_write_count 2 || fail_case 'reconnect did not start a new session'
[ "$(cat "$CASE_DIR/mock/wls_tx_speed")" = 10 ] || fail_case 'reconnect did not request 10'
pass_case

# A missing/read-failing node waits and resumes once the node becomes readable.
reset_case node_read_failure
printf '1\n' > "$CASE_DIR/mock/online"
printf '%s\n' "$TARGET_UUID" > "$CASE_DIR/mock/tx_uuid"
rm -f "$CASE_DIR/mock/wls_tx_speed"
start_worker || fail_case 'worker did not start'
wait_for_log 'fan request node is unreadable or invalid' || fail_case 'read failure was not recorded'
assert_no_write || exit 1
printf '8\n' > "$CASE_DIR/mock/wls_tx_speed"
wait_for_write_count 1 || fail_case 'worker did not recover after node became readable'
pass_case

# Failed write is logged and pauses the session instead of repeating blindly.
reset_case write_failure
printf '1\n' > "$CASE_DIR/mock/online"
printf '%s\n' "$TARGET_UUID" > "$CASE_DIR/mock/tx_uuid"
printf '5\n' > "$CASE_DIR/mock/wls_tx_speed"
FAN_TEST_WRITE_PATH=$CASE_DIR/missing-parent/write_target
export FAN_TEST_WRITE_PATH
start_worker || fail_case 'worker did not start'
wait_for_log 'automatic writes paused for this session' || fail_case 'failed write did not pause'
[ "$(write_count | tail -n 1)" -eq 1 ] || fail_case 'failed write was repeated'
printf '10\n' > "$CASE_DIR/mock/wls_tx_speed"
pass_case

# An identity change ends the session without a compensating write.
reset_case uuid_change
printf '1\n' > "$CASE_DIR/mock/online"
printf '%s\n' "$TARGET_UUID" > "$CASE_DIR/mock/tx_uuid"
printf '5\n' > "$CASE_DIR/mock/wls_tx_speed"
start_worker || fail_case 'worker did not start'
wait_for_write_count 1 || fail_case 'initial write did not occur'
printf '22.33.44.55\n' > "$CASE_DIR/mock/tx_uuid"
wait_for_log 'UUID changed to 22.33.44.55' || fail_case 'UUID change was not observed'
assert_one_write && pass_case

# State changes after the worker's original gate reads must cancel the pending write.
reset_case prewrite_disconnect
printf '1\n' > "$CASE_DIR/mock/online"
printf '%s\n' "$TARGET_UUID" > "$CASE_DIR/mock/tx_uuid"
printf '5\n' > "$CASE_DIR/mock/wls_tx_speed"
FAN_TEST_PREWRITE_MUTATION=offline
export FAN_TEST_PREWRITE_MUTATION
start_worker || fail_case 'worker did not start'
wait_for_log 'write canceled; wireless online precondition failed' || fail_case 'disconnect before write was not rejected'
assert_no_write || exit 1
[ "$(/bin/cat "$CASE_DIR/mock/online")" = 0 ] || fail_case 'disconnect mutation did not occur'
pass_case

reset_case prewrite_uuid_change
printf '1\n' > "$CASE_DIR/mock/online"
printf '%s\n' "$TARGET_UUID" > "$CASE_DIR/mock/tx_uuid"
printf '5\n' > "$CASE_DIR/mock/wls_tx_speed"
FAN_TEST_PREWRITE_MUTATION=uuid
export FAN_TEST_PREWRITE_MUTATION
start_worker || fail_case 'worker did not start'
wait_for_log 'write canceled; transmitter UUID precondition failed' || fail_case 'UUID change before write was not rejected'
assert_no_write || exit 1
[ "$(/bin/cat "$CASE_DIR/mock/tx_uuid")" = 22.33.44.55 ] || fail_case 'UUID mutation did not occur'
pass_case

reset_case prewrite_speed_10
printf '1\n' > "$CASE_DIR/mock/online"
printf '%s\n' "$TARGET_UUID" > "$CASE_DIR/mock/tx_uuid"
printf '5\n' > "$CASE_DIR/mock/wls_tx_speed"
FAN_TEST_PREWRITE_MUTATION=speed10
export FAN_TEST_PREWRITE_MUTATION
start_worker || fail_case 'worker did not start'
wait_for_log 'write canceled; fan request no longer matches startup precondition' || fail_case 'level 10 before write was not rejected'
assert_no_write || exit 1
[ "$(/bin/cat "$CASE_DIR/mock/wls_tx_speed")" = 10 ] || fail_case 'level-10 mutation did not occur'
pass_case

reset_case prewrite_speed_read_failure
printf '1\n' > "$CASE_DIR/mock/online"
printf '%s\n' "$TARGET_UUID" > "$CASE_DIR/mock/tx_uuid"
printf '5\n' > "$CASE_DIR/mock/wls_tx_speed"
FAN_TEST_PREWRITE_MUTATION=speed_unreadable
export FAN_TEST_PREWRITE_MUTATION
start_worker || fail_case 'worker did not start'
wait_for_log 'write canceled; fan request could not be re-read' || fail_case 'unreadable pre-write speed was not rejected'
assert_no_write || exit 1
[ ! -e "$CASE_DIR/mock/wls_tx_speed" ] || fail_case 'pre-write read-failure mutation did not occur'
pass_case

# Simultaneous service invocations are serialized by the worker lock.
reset_case duplicate_start
printf '0\n' > "$CASE_DIR/mock/online"
printf '%s\n' "$TARGET_UUID" > "$CASE_DIR/mock/tx_uuid"
start_service || fail_case 'primary service entry did not start the worker'
primary_pid=$(cat "$CASE_DIR/runtime/worker.pid")
sh "$MODULE_DIR/service.sh" >/dev/null 2>&1
wait_for_log 'service entry found existing worker' || fail_case 'service did not recognize the active worker'
[ "$(cat "$CASE_DIR/runtime/worker.pid")" = "$primary_pid" ] || fail_case 'active PID changed'
[ -d "$CASE_DIR/runtime/worker.lockdir" ] || fail_case 'active lock was removed'
pass_case

# An unverified stale PID is reclaimed without signaling that PID.
reset_case stale_lock
mkdir -p "$CASE_DIR/runtime/worker.lockdir"
printf '99999999\n' > "$CASE_DIR/runtime/worker.lockdir/pid"
printf '0\n' > "$CASE_DIR/mock/online"
start_worker || fail_case 'worker did not reclaim a stale lock'
[ -f "$CASE_DIR/runtime/worker.pid" ] || fail_case 'worker PID was not published after recovery'
[ ! -d "$CASE_DIR/runtime/worker.lockdir.stale.$WORKER_PID" ] || fail_case 'stale lock directory was left behind'
pass_case

# The disable marker stops the worker without changing the last fan request.
reset_case disable_marker
printf '1\n' > "$CASE_DIR/mock/online"
printf '%s\n' "$TARGET_UUID" > "$CASE_DIR/mock/tx_uuid"
printf '5\n' > "$CASE_DIR/mock/wls_tx_speed"
start_worker || fail_case 'worker did not start'
wait_for_write_count 1 || fail_case 'initial write did not occur'
: > "$CASE_DIR/disable"
wait_for_log 'module disable marker detected' || fail_case 'disable marker was not observed'
[ "$(cat "$CASE_DIR/mock/wls_tx_speed")" = 10 ] || fail_case 'disable changed the fan request'
pass_case

# Uninstall stops only the verified worker and leaves an unrelated canary alive.
reset_case uninstall
printf '0\n' > "$CASE_DIR/mock/online"
printf '%s\n' "$TARGET_UUID" > "$CASE_DIR/mock/tx_uuid"
start_worker || fail_case 'worker did not start'
/bin/sleep 30 >/dev/null 2>&1 &
canary_pid=$!
sh "$MODULE_DIR/uninstall.sh" >/dev/null 2>&1
wait_for_log 'worker stopped pid=' || fail_case 'uninstall did not stop the verified worker'
wait "$WORKER_PID" 2>/dev/null || :
WORKER_PID=
kill -0 "$canary_pid" 2>/dev/null || fail_case 'uninstall affected unrelated canary process'
kill "$canary_pid" 2>/dev/null || :
wait "$canary_pid" 2>/dev/null || :
WORKER_PID=
pass_case

# Failure to create the runtime/log directory must not prevent marker handling
# or signaling the verified worker, and must not affect an unrelated process.
reset_case uninstall_log_dir_failure
printf '0\n' > "$CASE_DIR/mock/online"
printf '%s\n' "$TARGET_UUID" > "$CASE_DIR/mock/tx_uuid"
start_worker || fail_case 'worker did not start'
/bin/sleep 30 >/dev/null 2>&1 &
canary_pid=$!
FAN_TEST_FAIL_RUNTIME_MKDIR=1
export FAN_TEST_FAIL_RUNTIME_MKDIR
sh "$MODULE_DIR/uninstall.sh" >/dev/null 2>&1 || fail_case 'uninstall failed when runtime logging was unavailable'
FAN_TEST_FAIL_RUNTIME_MKDIR=0
export FAN_TEST_FAIL_RUNTIME_MKDIR
[ -f "$CASE_DIR/disable" ] || fail_case 'uninstall did not create the disable marker'
wait "$WORKER_PID" 2>/dev/null || fail_case 'verified worker did not stop after uninstall'
WORKER_PID=
kill -0 "$canary_pid" 2>/dev/null || fail_case 'uninstall affected unrelated canary process'
kill "$canary_pid" 2>/dev/null || :
wait "$canary_pid" 2>/dev/null || :
pass_case

# Rotation keeps three numbered files and bounds the active log.
reset_case log_rotation
printf '%0258000d' 0 > "$CASE_DIR/runtime/fan_control.log"
printf 'old one\n' > "$CASE_DIR/runtime/fan_control.log.1"
printf 'old two\n' > "$CASE_DIR/runtime/fan_control.log.2"
printf 'old three\n' > "$CASE_DIR/runtime/fan_control.log.3"
printf '0\n' > "$CASE_DIR/mock/online"
start_worker || fail_case 'worker did not start'
[ -f "$CASE_DIR/runtime/fan_control.log.1" ] || fail_case 'old active log was not rotated'
[ -f "$CASE_DIR/runtime/fan_control.log.2" ] || fail_case 'first retained log was not shifted'
[ -f "$CASE_DIR/runtime/fan_control.log.3" ] || fail_case 'second retained log was not shifted'
[ ! -f "$CASE_DIR/runtime/fan_control.log.4" ] || fail_case 'rotation retained too many files'
pass_case

# Minimum write spacing and per-session rolling ceiling are enforced.
reset_case write_limits
printf '1\n' > "$CASE_DIR/mock/online"
printf '%s\n' "$TARGET_UUID" > "$CASE_DIR/mock/tx_uuid"
printf '5\n' > "$CASE_DIR/mock/wls_tx_speed"
start_worker || fail_case 'worker did not start'
wait_for_write_count 1 || fail_case 'initial write did not occur'
first_epoch=$(grep 'WRITE attempt=1 ' "$CASE_DIR/runtime/fan_control.log" | sed 's/.*epoch=\([0-9][0-9]*\).*/\1/')
printf '5\n' > "$CASE_DIR/mock/wls_tx_speed"
wait_for_write_count 2 || fail_case 'second confirmed override did not occur after minimum interval'
second_epoch=$(grep 'WRITE attempt=2 ' "$CASE_DIR/runtime/fan_control.log" | sed 's/.*epoch=\([0-9][0-9]*\).*/\1/')
[ "$((second_epoch - first_epoch))" -ge 3 ] || fail_case 'minimum write spacing was violated'
printf '5\n' > "$CASE_DIR/mock/wls_tx_speed"
wait_for_write_count 3 || fail_case 'third write did not occur'
printf '5\n' > "$CASE_DIR/mock/wls_tx_speed"
wait_for_log 'reached 3 writes in 60s' || fail_case 'rolling write ceiling did not pause session'
[ "$(write_count | tail -n 1)" -eq 3 ] || fail_case 'write ceiling was exceeded'
pass_case

# Production code has one mapped write destination and one write operation.
CURRENT_CASE=sysfs_write_audit
if grep -F 'SYSFS_SPEED=/sys/devices/virtual/xm_power/wireless_master/wls_tx_speed' \
    "$MODULE_DIR/common.sh" >/dev/null &&
    grep -F 'SYSFS_WRITE_TARGET=$SYSFS_SPEED' "$MODULE_DIR/common.sh" >/dev/null &&
    [ "$(grep -F '> "$SYSFS_WRITE_TARGET"' "$MODULE_DIR/worker.sh" | wc -l)" -eq 1 ]; then
    pass_case
else
    fail_case 'production sysfs write target or operation count is invalid'
fi

for shell_script in "$MODULE_DIR/common.sh" "$MODULE_DIR/service.sh" \
    "$MODULE_DIR/worker.sh" "$MODULE_DIR/uninstall.sh" \
    "$MODULE_DIR/diagnose.sh" "$TEST_DIR/test_worker.sh"; do
    sh -n "$shell_script" || fail_case "POSIX shell syntax check failed: $shell_script"
done
CURRENT_CASE=posix_shell_syntax
pass_case

if command -v shellcheck >/dev/null 2>&1; then
    shellcheck -s sh "$MODULE_DIR/common.sh" "$MODULE_DIR/service.sh" \
        "$MODULE_DIR/worker.sh" "$MODULE_DIR/uninstall.sh" \
        "$MODULE_DIR/diagnose.sh" "$TEST_DIR/test_worker.sh" ||
        fail_case 'ShellCheck reported an issue'
    printf '%s\n' 'ShellCheck: PASS'
else
    printf '%s\n' 'ShellCheck: unavailable on this host'
fi

stop_worker
printf '\nSummary: %s passed, %s failed\n' "$PASS_COUNT" "$FAIL_COUNT"
if [ "$FAIL_COUNT" -ne 0 ]; then
    exit 1
fi

rm -rf "$TEST_ROOT"

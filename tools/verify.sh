#!/usr/bin/env bash
# Run from any directory. Set ODIN to select the compiler.
# BIFROST_DXVK=0|1 overrides DXVK detection on Linux. BIFROST_GPU_ICD=/abs/intel_icd.json runs `full` on Intel
# inside a private nested KWin (see hardware_full).
set -euo pipefail
# Background jobs keep this script's process group: setsid must not fork, or the session id is not hw_pid.
set +m
cd "$(dirname "$0")/.."
export ODIN=${ODIN:-odin}
mode=${1:-unit}
case $mode in
    unit|live|full) ;;
    *) echo 'Usage: tools/verify.sh [unit|live|full]' >&2; exit 2 ;;
esac
if [[ -n ${BIFROST_DXVK+x} && $BIFROST_DXVK != 0 && $BIFROST_DXVK != 1 ]]; then
    echo "BIFROST_DXVK accepts only 0 or 1, got '$BIFROST_DXVK'" >&2
    exit 2
fi
mkdir -p build/tmp
# Compiler intermediates stay under this checkout's build/, not /tmp.
export TMPDIR="$PWD/build/tmp" TEMP="$PWD/build/tmp" TMP="$PWD/build/tmp"

# Every mode writes build/<name> and build/<name>.log, so two runs would clobber each other. One gate lock covers
# all lanes. The hardware lane's inner run carries the outer run's token (BIFROST_VERIFY_GATE_TOKEN, set only by
# this script) and does not take the lock again. A lock left by a killed run is reported, never stolen.
lock=$PWD/build/verify.lock
lock_owned=0
gate_token=""
inner_run=0
xvfb_pid=""
xvfb_run=""
openbox_pid=""
# Per stage (compile and run). A stage over this limit is killed and fails the gate.
stage_limit=1200
# Intel lane caps: the nested session as a whole (six stage limits; a full run is many short stages), and the
# vulkaninfo device query, which answers in seconds on a working driver.
session_limit=$((stage_limit * 6))
query_limit=60
hw_run=""
hw_pid=""
lsan_obj=""
# setsid made the nested session its own session. timeout starts each stage in a process group of its own, so a
# group signal misses stage processes. Signal by session id: only members of this session match.
session_pids() {
    ps -e -o pid= -o sid= 2>/dev/null | awk -v s="$1" '$2 == s { print $1 }'
}
kill_session() {
    local sid=$1 pids
    pids=$(session_pids "$sid")
    [[ -n $pids ]] || return 0
    kill -TERM $pids 2>/dev/null || true
    for _ in {1..50}; do
        pids=$(session_pids "$sid")
        [[ -n $pids ]] || return 0
        sleep 0.1
    done
    kill -KILL $pids 2>/dev/null || true
}
cleanup() {
    if [[ -n $hw_pid ]]; then kill_session "$hw_pid"; fi
    # Private homes, runtime dir and sockets go. Logs stay in $hw_run.
    if [[ -n $hw_run ]]; then rm -rf -- "$hw_run/xdg"; fi
    if [[ -n $openbox_pid ]]; then
        kill -TERM "$openbox_pid" 2>/dev/null || true
        wait "$openbox_pid" 2>/dev/null || true
    fi
    if [[ -n $xvfb_pid ]]; then
        kill -TERM "$xvfb_pid" 2>/dev/null || true
        wait "$xvfb_pid" 2>/dev/null || true
    fi
    if [[ -n $xvfb_run ]]; then rm -rf -- "$xvfb_run"; fi
    if (( lock_owned )); then rm -rf -- "$lock"; fi
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP

gate_lock() {
    if [[ -n ${BIFROST_VERIFY_GATE_TOKEN:-} && -f $lock/token && $(< "$lock/token") == "$BIFROST_VERIFY_GATE_TOKEN" ]]; then
        gate_token=$BIFROST_VERIFY_GATE_TOKEN
        inner_run=1
        return 0
    fi
    if ! mkdir "$lock" 2>/dev/null; then
        holder=$(cat "$lock/pid" 2>/dev/null || echo unknown)
        echo "another verify run holds $lock (pid $holder). Wait for it. If that run is dead, remove $lock." >&2
        return 2
    fi
    lock_owned=1
    gate_token=$$.$RANDOM$RANDOM$RANDOM
    printf '%s\n' "$$" > "$lock/pid"
    printf '%s\n' "$gate_token" > "$lock/token"
}
gate_lock || exit $?

# Opt-in Intel lane: BIFROST_GPU_ICD=/abs/intel_icd.json with `full` on Linux. The same script runs again inside
# a private nested KWin (--virtual --xwayland) whose env is rebuilt with env -i, so the caller's DISPLAY,
# WAYLAND_DISPLAY, bus and runtime dirs never reach it.
# The only result is the inner `verify.sh full` exit status, written by the session. KWin's exit code is not used.
hardware_full() {
    local icd=$BIFROST_GPU_ICD host_display=${DISPLAY:-} odin_path xdg sock tool d devices status i deadline
    if [[ $mode != full ]]; then echo "BIFROST_GPU_ICD is only for 'verify.sh full'" >&2; return 2; fi
    if [[ $(uname -s) != Linux ]]; then echo "BIFROST_GPU_ICD needs Linux, got $(uname -s)" >&2; return 2; fi
    if [[ -z $icd || $icd != /* || ! -f $icd ]]; then
        echo "BIFROST_GPU_ICD must be an absolute path to an existing Intel ICD file, got '$icd'" >&2
        return 2
    fi
    for tool in kwin_wayland dbus-run-session Xwayland setsid vulkaninfo timeout ps awk xauth mcookie ss python3; do
        command -v "$tool" >/dev/null 2>&1 || { echo "BIFROST_GPU_ICD needs $tool on PATH" >&2; return 2; }
    done
    # DXVK stages and their LeakSanitizer checks run only when this library exists. Refuse rather than skip them.
    if [[ ! -f build/libdxvk_d3d9.so.0 ]]; then
        echo "BIFROST_GPU_ICD needs build/libdxvk_d3d9.so.0 so the DXVK stages run" >&2
        return 2
    fi
    odin_path=$(command -v "$ODIN") || { echo "ODIN not found: $ODIN" >&2; return 2; }
    odin_path=$(readlink -f "$odin_path")
    hw_run=$(mktemp -d "$PWD/build/verify-hw-XXXXXX")
    xdg=$hw_run/xdg
    sock=$xdg/run/vk-desk
    # KWin's Wayland socket path must fit sun_path (107 bytes plus NUL).
    if (( ${#sock} > 107 )); then
        echo "BIFROST_GPU_ICD: checkout path too long for the KWin socket ($sock); use a shorter checkout path" >&2
        return 2
    fi
    for d in home run config cache data state; do mkdir -p -m 700 "$xdg/$d"; done

    # Session program: an X cookie for the private Xwayland, a display that is not the caller's, a TCP-free
    # listener, a cookie isolation check, then the normal full suite. Values are quoted by printf %q; the body is static.
    {
        printf '#!/usr/bin/env bash\nRUN=%q\nXDG=%q\nREPO=%q\nICD=%q\nHOST_DISPLAY=%q\nODIN=%q\nTOKEN=%q\nQUERY=%q\n' \
            "$hw_run" "$xdg" "$PWD" "$icd" "$host_display" "$odin_path" "$gate_token" "$query_limit"
        cat <<'SESSION'
: > "$RUN/session.started"
[[ -S $XDG/run/vk-desk ]] || { echo "session: KWin socket is not in the private runtime dir" >&2; exit 1; }
XAUTHF=$XDG/run/.Xauthority
rm -f -- "$XAUTHF"
(umask 077; : > "$XAUTHF")
# Every cookie reaches xauth on stdin (`source -`), never argv, so `ps` and traces never show it.
# The server reads this file at start, so the cookie is in it before Xwayland. `xauth generate` would contact a
# live display, which does not exist yet, so the 128-bit random value comes from mcookie and xauth stores it.
# The client entry for the display number is added once -displayfd reports it, with the same cookie value.
cookie=$(mcookie) || { echo "session: mcookie failed" >&2; exit 1; }
[[ $cookie =~ ^[0-9a-f]{32}$ ]] || { echo "session: mcookie gave no 128-bit cookie" >&2; exit 1; }
printf 'add :0 MIT-MAGIC-COOKIE-1 %s\n' "$cookie" | xauth -f "$XAUTHF" source - >/dev/null 2>&1 ||
    { echo "session: xauth could not store the cookie" >&2; exit 1; }
# KWin's lazy --xwayland exports a DISPLAY that never listens, so Xwayland is started here.
Xwayland -noreset -displayfd 3 -nolisten tcp -auth "$XAUTHF" 3>"$RUN/display.txt" >"$RUN/xwayland.log" 2>&1 &
xpid=$!
for ((i = 0; i < 150; i++)); do
    [[ -s $RUN/display.txt ]] && break
    kill -0 "$xpid" 2>/dev/null || break
    sleep 0.1
done
number=$(tr -d '\n' < "$RUN/display.txt" 2>/dev/null)
case $number in
    ''|*[!0-9]*) echo "session: Xwayland published no display; see $RUN/xwayland.log" >&2; exit 1 ;;
esac
disp=:$number
[[ $disp != "$HOST_DISPLAY" ]] || { echo "session: $disp is the caller's display; refusing" >&2; exit 1; }
printf 'add %s MIT-MAGIC-COOKIE-1 %s\n' "$disp" "$cookie" | xauth -f "$XAUTHF" source - >/dev/null 2>&1 ||
    { echo "session: xauth could not add the $disp entry" >&2; exit 1; }
# No TCP listener may belong to Xwayland (-nolisten tcp). ss must run, or the check fails.
ss -Htlnp >"$RUN/tcp-listeners.txt" 2>&1 || { echo "session: ss failed; see $RUN/tcp-listeners.txt" >&2; exit 1; }
if grep -q "pid=$xpid," "$RUN/tcp-listeners.txt"; then echo "session: Xwayland listens on TCP" >&2; exit 1; fi
cd "$REPO" || exit 1
[[ -f .support/vk-env ]] && . .support/vk-env
[[ -f .support/x-env ]] && . .support/x-env
export DISPLAY=$disp XAUTHORITY="$XAUTHF" ODIN DXVK_LOG_PATH="$RUN" BIFROST_VERIFY_GATE_TOKEN=$TOKEN
unset WAYLAND_DISPLAY VK_ICD_FILENAMES VK_ADD_DRIVER_FILES
export VK_DRIVER_FILES=$ICD DXVK_WSI_DRIVER=GLFW
export LD_LIBRARY_PATH="$REPO/build${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
# The loader must expose only Intel devices, so the suites cannot run on a software ICD.
# A hung driver or loader cannot hold the session: the query is capped at QUERY seconds (timeout exits 124 or 137).
vq=0
timeout -k 2s "$QUERY" vulkaninfo --summary >"$RUN/vulkan-summary.txt" 2>&1 || vq=$?
if (( vq == 124 || vq == 137 )); then echo "session: vulkaninfo did not finish within ${QUERY}s on $ICD" >&2; exit 1; fi
(( vq == 0 )) || { echo "session: vulkaninfo failed on $ICD; see $RUN/vulkan-summary.txt" >&2; exit 1; }
devices=$(sed -n 's/^[[:space:]]*deviceName[[:space:]]*=[[:space:]]*//p' "$RUN/vulkan-summary.txt")
if [[ -z $devices ]] || grep -qv Intel <<<"$devices"; then
    echo "session: $ICD must expose only Intel devices, got: ${devices:-none}" >&2
    exit 1
fi
# Cookie isolation: right cookie accepted; no cookie and a wrong cookie refused. Only this display's socket is used.
python3 -I "$REPO/tools/xwayland_check.py" "$number" "$XAUTHF" || { echo "session: Xwayland cookie check failed" >&2; exit 1; }
echo "hardware: display=$disp icd=$ICD device=$devices"
: > "$RUN/inner.started"
"$REPO/tools/verify.sh" full
status=$?
echo "$status" > "$RUN/inner.status"
exit "$status"
SESSION
    } > "$hw_run/session.sh"
    chmod 755 "$hw_run/session.sh"

    setsid env -i HOME="$xdg/home" USER="$(id -un)" PATH="$(dirname "$odin_path"):/usr/bin:/bin" LANG=C.UTF-8 \
        TERM=dumb XDG_RUNTIME_DIR="$xdg/run" XDG_CONFIG_HOME="$xdg/config" XDG_CACHE_HOME="$xdg/cache" \
        XDG_DATA_HOME="$xdg/data" XDG_STATE_HOME="$xdg/state" XDG_SESSION_TYPE=wayland TMPDIR="$TMPDIR" TEMP="$TMPDIR" TMP="$TMPDIR" \
        KWIN_COMPOSE=O2 BIFROST_VERIFY_GATE_TOKEN="$gate_token" \
        dbus-run-session -- kwin_wayland --virtual --xwayland --no-lockscreen --no-global-shortcuts \
        --no-kactivities --socket vk-desk --width 1920 --height 1080 --exit-with-session "$hw_run/session.sh" \
        >"$hw_run/kwin-session.log" 2>&1 &
    hw_pid=$!
    # Bounded wait (15 s) for the session program to start. Stops early if KWin exits.
    for ((i = 0; i < 150; i++)); do
        [[ -f $hw_run/session.started ]] && break
        kill -0 "$hw_pid" 2>/dev/null || break
        sleep 0.1
    done
    if [[ ! -f $hw_run/session.started ]]; then
        echo "private KWin session did not start its session program; log $hw_run/kwin-session.log:" >&2
        tail -n 40 "$hw_run/kwin-session.log" >&2 2>/dev/null || true
        return 1
    fi
    # Bounded wait. A stuck compositor or inner run is stopped at session_limit; the exit cleanup kills the session.
    # kill -0 also matches a zombie, so the loop ends once bash has reaped the session.
    deadline=$((SECONDS + session_limit))
    while kill -0 "$hw_pid" 2>/dev/null; do
        if (( SECONDS >= deadline )); then
            echo "private KWin session did not finish within ${session_limit}s; stopping it. Log $hw_run/kwin-session.log" >&2
            return 1
        fi
        sleep 1
    done
    wait "$hw_pid" 2>/dev/null || true
    if [[ ! -f $hw_run/inner.started || ! -s $hw_run/inner.status ]]; then
        echo "private KWin session ended without running the inner verify; log $hw_run/kwin-session.log:" >&2
        tail -n 40 "$hw_run/kwin-session.log" >&2 2>/dev/null || true
        return 1
    fi
    status=$(< "$hw_run/inner.status")
    if [[ ! $status =~ ^[0-9]+$ ]]; then
        echo "unreadable inner status '$status' in $hw_run/inner.status" >&2
        return 1
    fi
    echo "run dir: $hw_run"
    if (( status != 0 )); then
        echo "hardware verify full failed with exit $status. Inner logs are in $PWD/build." >&2
        return "$status"
    fi
    devices=$(sed -n 's/^[[:space:]]*deviceName[[:space:]]*=[[:space:]]*//p' "$hw_run/vulkan-summary.txt")
    echo "hardware verify full passed on $devices (private KWin, $icd)"
}

# The Intel lane never falls back to the portable lane: the variable set means the hardware run or nothing.
if [[ -n ${BIFROST_GPU_ICD+x} ]]; then
    hardware_full || exit $?
    exit 0
fi
"$ODIN" version
flags=(-vet -strict-style -thread-count:2 -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true)
live=(-define:BIFROST_GPU=true -define:BIFROST_WSI=true)
# Private display for every non-unit Linux run that verify.sh owns: a private Xvfb here, or the nested Xwayland
# that the Intel lane's session already started (inner_run). The caller's DISPLAY, WAYLAND_DISPLAY and XAUTHORITY
# are never used. The Xvfb gets its own cookie (-auth) and no TCP listener, and its cookie isolation is checked.
start_private_xvfb() {
    local host=${DISPLAY:-} number="" i cookie ready supported
    if ! command -v Xvfb >/dev/null 2>&1; then
        echo "non-unit Linux runs need Xvfb on PATH. No display was used." >&2
        return 1
    fi
    for tool in xauth mcookie python3; do
        command -v "$tool" >/dev/null 2>&1 || { echo "non-unit Linux runs need $tool on PATH" >&2; return 1; }
    done
    xvfb_run=$(mktemp -d "$PWD/build/xvfb-XXXXXX")
    cookie=$(mcookie) || return 1
    [[ $cookie =~ ^[0-9a-f]{32}$ ]] || { echo "mcookie gave no 128-bit cookie" >&2; return 1; }
    (umask 077; : > "$xvfb_run/xauth")
    printf 'add :0 MIT-MAGIC-COOKIE-1 %s\n' "$cookie" | xauth -f "$xvfb_run/xauth" source - >/dev/null 2>&1 || return 1
    Xvfb -noreset -displayfd 3 -screen 0 1280x960x24 -nolisten tcp -auth "$xvfb_run/xauth" \
        3>"$xvfb_run/display.txt" >"$xvfb_run/xvfb.log" 2>&1 &
    xvfb_pid=$!
    for ((i = 0; i < 150; i++)); do
        [[ -s $xvfb_run/display.txt ]] && break
        kill -0 "$xvfb_pid" 2>/dev/null || break
        sleep 0.1
    done
    number=$(tr -d '\n' < "$xvfb_run/display.txt" 2>/dev/null) || true
    case $number in
        ''|*[!0-9]*) echo "Xvfb published no display; see $xvfb_run/xvfb.log" >&2; return 1 ;;
    esac
    [[ ":$number" != "$host" ]] || { echo "Xvfb :$number is the caller's display; refusing" >&2; return 1; }
    printf 'add :%s MIT-MAGIC-COOKIE-1 %s\n' "$number" "$cookie" | xauth -f "$xvfb_run/xauth" source - >/dev/null 2>&1 || return 1
    export DISPLAY=":$number" XAUTHORITY="$xvfb_run/xauth"
    unset WAYLAND_DISPLAY
    python3 -I tools/xwayland_check.py "$number" "$xvfb_run/xauth" || {
        echo "private Xvfb cookie check failed" >&2
        return 1
    }
    if [[ ${BIFROST_CI_OPENBOX:-} == 1 ]]; then
        for tool in openbox xprop; do
            command -v "$tool" >/dev/null 2>&1 || { echo "BIFROST_CI_OPENBOX=1 needs $tool on PATH" >&2; return 1; }
        done
        env -u WAYLAND_DISPLAY DISPLAY="$DISPLAY" XAUTHORITY="$XAUTHORITY" openbox --sm-disable \
            >"$xvfb_run/openbox.log" 2>&1 &
        openbox_pid=$!
        ready=0
        for ((i = 0; i < 50; i++)); do
            if ! kill -0 "$openbox_pid" 2>/dev/null; then
                echo "openbox exited before publishing _NET_WM_STATE_FULLSCREEN on $DISPLAY; see $xvfb_run/openbox.log" >&2
                tail -n 20 "$xvfb_run/openbox.log" >&2 2>/dev/null || true
                return 1
            fi
            if supported=$(xprop -root _NET_SUPPORTED 2>/dev/null) && grep -q '_NET_WM_STATE_FULLSCREEN' <<<"$supported"; then
                ready=1
                break
            fi
            sleep 0.1
        done
        if (( ! ready )); then
            echo "openbox did not publish _NET_WM_STATE_FULLSCREEN on $DISPLAY within 5s; see $xvfb_run/openbox.log" >&2
            tail -n 20 "$xvfb_run/openbox.log" >&2 2>/dev/null || true
            return 1
        fi
        echo "openbox: _NET_WM_STATE_FULLSCREEN ready on $DISPLAY"
    fi
    echo "display: private Xvfb $DISPLAY, cookie checked"
}

d3d9_hints=()
if [[ $mode != unit && $(uname -s) == Linux ]]; then
    if (( ! inner_run )); then start_private_xvfb || exit 1; fi
    if [[ -z ${DISPLAY:-} ]]; then echo "no private display for the non-unit Linux run" >&2; exit 1; fi
    # Pixel readback uses X11 calls; force X11 so a Wayland session cannot skip them silently.
    unset WAYLAND_DISPLAY
    export XDG_SESSION_TYPE=x11
    live+=(-define:BIFROST_X11=true)
    # The VISIBLE-restored GLFW probe runs on every private display verify.sh owns. Nothing is skipped for it.
    d3d9_hints=(-define:BIFROST_D3D9_VISIBLE_HINTS=true)
    echo "d3d9: VISIBLE-restored hint check on the private display $DISPLAY"
fi

# Every stage runs under timeout: a hang is killed, the stage fails, and timeout's process group goes with it.
bounded() {
    timeout -k 6s "$stage_limit" "$@"
}

checked() {
    local log="build/$1.log" rc=0
    shift
    bounded "$@" 2>&1 | tee "$log" && rc=0 || rc=$?
    if (( rc == 124 || rc == 137 )); then
        echo "stage $1 timed out after ${stage_limit}s. See $log." >&2
        return 1
    fi
    (( rc == 0 )) || return 1
    if grep -Eq 'Validation (Error|Warning)|VUID-|SYNC-HAZARD|AddressSanitizer:|LeakSanitizer:' "$log"; then
        echo "Validation findings in $log" >&2
        return 1
    fi
}

suite() {
    local name=$1 package=$2
    shift 2
    checked "$name" "$ODIN" test "$package" "${flags[@]}" -out:"build/$name" "$@"
}

# LeakSanitizer exit check, built once per run into build/ and linked into each ASan binary. Nothing is written
# into a source package, so a failed compile or an interrupt leaves the tree as it was. Odin's test runner exits
# with SYS_exit_group, which skips LeakSanitizer, so the link wraps runtime::exit (-Wl,--wrap=runtime::exit).
# No suppressions: a leak fails the suite. The marker is required in each log so a skipped check fails the stage.
lsan_build() {
    local dir=build/lsan-wrap symbolizer=""
    rm -rf -- "$dir"
    mkdir -p "$dir"
    symbolizer=$(command -v llvm-symbolizer) || true
    [[ -n $symbolizer ]] && symbolizer=$(readlink -f "$symbolizer")
    {
        printf 'package bifrost_lsanwrap\n\n'
        cat <<'ODIN'
foreign import bifrost_lsan "system:c"

foreign bifrost_lsan {
	__lsan_do_recoverable_leak_check :: proc "c" () -> i32 ---
	@(link_name = "write")
	bifrost_lsan_write :: proc "c" (fd: i32, buf: rawptr, count: uint) -> int ---
}

foreign bifrost_lsan {
	@(link_name = "__real_runtime::exit")
	bifrost_lsan_real_exit :: proc "contextless" (code: int) -> ! ---
}

@(link_name = "__lsan_default_options", require)
bifrost_lsan_options :: proc "c" () -> cstring {
	return "external_symbolizer_path=@SYMBOLIZER@"
}

@(link_name = "__wrap_runtime::exit", require)
bifrost_lsan_exit :: proc "contextless" (code: int) -> ! {
	marker := "BIFROST_LSAN_CHECK: running\n"
	bifrost_lsan_write(2, rawptr(raw_data(marker)), len(marker))
	if __lsan_do_recoverable_leak_check() != 0 {
		bifrost_lsan_real_exit(23)
	}
	bifrost_lsan_real_exit(code)
}
ODIN
    } > "$dir/wrap.odin"
    sed -i -e "s|@SYMBOLIZER@|$symbolizer|" "$dir/wrap.odin"
    if ! bounded "$ODIN" build "$dir" -build-mode:obj -vet -strict-style -out:"$dir/lsanwrap.o" >"$dir/build.log" 2>&1; then
        cat "$dir/build.log" >&2
        echo "LeakSanitizer exit check failed to compile. See $dir/build.log." >&2
        return 1
    fi
    # -build-mode:obj writes one object per package, the runtime included. Only the wrapper's own object is linked:
    # the runtime objects would duplicate the test binary's runtime.
    lsan_obj=$PWD/$dir/lsanwrap-bifrost_lsanwrap.o
    if [[ ! -f $lsan_obj ]]; then
        echo "LeakSanitizer exit check object missing: $lsan_obj" >&2
        return 1
    fi
}

# libX11 stays resident (DT_NEEDED) so its tables are still mapped at the exit check. Without it,
# the dlclose at unload is reported as a leak. This is linking, not a suppression.
lsan_extra_flags() {
    local flags="-Wl,--wrap=runtime::exit $lsan_obj" lib
    lib=$(${CC:-cc} -print-file-name=libX11.so)
    if [[ $lib == /* && -f $lib ]]; then
        flags+=" -Wl,--no-as-needed -lX11 -Wl,--as-needed"
    fi
    printf '%s' "$flags"
}

# One ASan suite with the LeakSanitizer exit check. Linux only; the caller routes other platforms to suite.
lsan_suite() {
    local name=$1 package=$2
    shift 2
    checked "$name" "$ODIN" test "$package" "${flags[@]}" -sanitize:address \
        "-extra-linker-flags:$(lsan_extra_flags)" -out:"build/$name" "$@" || return 1
    if ! grep -q 'BIFROST_LSAN_CHECK: running' "build/$name.log"; then
        echo "LeakSanitizer exit check did not run for $package" >&2
        return 1
    fi
}

# Every ASan suite goes through here: LeakSanitizer on Linux, plain AddressSanitizer elsewhere.
asan_suite() {
    local name=$1 package=$2
    shift 2
    if [[ $(uname -s) == Linux ]]; then
        lsan_suite "$name" "$package" "$@"
    else
        suite "$name" "$package" "$@" -sanitize:address
    fi
}

# Negative control for the wrapped exit check. A deliberate leak must fail with exit 23 and a direct
# leak report. Anything else means LeakSanitizer did not run, so the wrapped suites prove nothing.
# Not run through `checked`: that treats the expected LeakSanitizer line as a failure.
lsan_sentinel() {
    local status=0
    bounded "$ODIN" test tools/lsan_sentinel -o:none -vet -strict-style -thread-count:2 -sanitize:address \
        "-extra-linker-flags:$(lsan_extra_flags)" -out:build/lsan-sentinel >build/lsan-sentinel.log 2>&1 || status=$?
    if (( status != 23 )) || ! grep -q 'BIFROST_LSAN_CHECK: running' build/lsan-sentinel.log ||
        ! grep -q 'Direct leak of' build/lsan-sentinel.log; then
        echo "LeakSanitizer sentinel did not report its deliberate leak (exit $status). See build/lsan-sentinel.log." >&2
        return 1
    fi
    echo 'LeakSanitizer sentinel: deliberate leak reported (exit 23)'
}

suite unit tests -all-packages
suite studio-tests examples/studio
suite viewer-tests examples/viewer
suite mesh-tests examples/mesh
suite counter-tests examples/counter
suite updates-tests examples/updates
bounded "$ODIN" check examples/viewport -vet -strict-style -thread-count:2
bounded "$ODIN" check examples/bench -vet -strict-style -thread-count:2
bounded "$ODIN" check examples/components_bench -vet -strict-style -thread-count:2
bounded "$ODIN" check examples/frame_bench -vet -strict-style -thread-count:2
bounded "$ODIN" check examples/frame_bench -vet -strict-style -thread-count:2 -define:BIFROST_BENCH_CACHE=true -define:BIFROST_BENCH_PRESENT=true
bounded "$ODIN" check examples/decorations -vet -strict-style -thread-count:2
dxvk=0
dxvk_reason=""
if [[ $(uname -s) == Linux ]]; then
    bounded "$ODIN" check examples/d3d9 -vet -strict-style -thread-count:2
    lib_present=0
    if [[ -f build/libdxvk_d3d9.so.0 ]]; then lib_present=1; fi
    case ${BIFROST_DXVK-} in
        0) dxvk_reason="BIFROST_DXVK=0" ;;
        1)
            if (( ! lib_present )); then
                echo "BIFROST_DXVK=1 but build/libdxvk_d3d9.so.0 is missing (tools/build-dxvk.sh)" >&2
                exit 2
            fi
            dxvk=1 ;;
        *)
            if (( lib_present )); then dxvk=1; else dxvk_reason="build/libdxvk_d3d9.so.0 missing (tools/build-dxvk.sh)"; fi ;;
    esac
else
    dxvk_reason="DXVK is Linux-only in this gate ($(uname -s))"
fi
if (( dxvk )); then
    echo "dxvk: enabled (build/libdxvk_d3d9.so.0)"
else
    echo "DXVK stages skipped: $dxvk_reason"
fi
# A Linux live or full run without DXVK passed without its DXVK stages. Say so at the end, not only at the top.
finish_note() {
    if [[ $(uname -s) == Linux && $dxvk == 0 && $mode != unit ]]; then
        echo "verify $mode INCOMPLETE: DXVK stages skipped ($dxvk_reason)."
    fi
}
# d3d9 package tests run once in `tests` (live, asan), and once per example package below.
d3d9_live=()
if [[ $dxvk == 1 ]]; then
    d3d9_live=(-define:BIFROST_D3D9_LIVE=true)
fi
if [[ $mode == unit ]]; then exit 0; fi

if [[ $mode == full ]]; then
    for shader in gpu/shaders/*.spv examples/viewport/model/*.spv; do
        bounded spirv-val --target-env vulkan1.0 "$shader"
    done
    case ":${VK_INSTANCE_LAYERS:-}:" in
        *:VK_LAYER_KHRONOS_validation:*) ;;
        *) export VK_INSTANCE_LAYERS="VK_LAYER_KHRONOS_validation${VK_INSTANCE_LAYERS:+:$VK_INSTANCE_LAYERS}" ;;
    esac
    export VK_LAYER_VALIDATE_SYNC=1
fi
suite live tests -all-packages "${live[@]}" "${d3d9_live[@]}" "${d3d9_hints[@]}"
suite model-tests examples/viewport/model -define:BIFROST_GPU=true
if [[ $dxvk == 1 ]]; then
    export DXVK_WSI_DRIVER=GLFW DXVK_LOG_PATH=none DXVK_SHADER_CACHE_PATH="$PWD/build"
    suite dxvk-tests examples/d3d9 -define:BIFROST_D3D9_LIVE=true
    suite dxvk-model examples/d3d9/model -define:BIFROST_D3D9_LIVE=true
    suite dxvk-producer examples/d3d9/producer -define:BIFROST_D3D9_LIVE=true
fi
if [[ $mode == live ]]; then
    suite viewport-tests examples/viewport
    finish_note
    exit 0
fi
# The Vulkan loader can ignore a missing layer. Verify actual activation.
VK_LOADER_DEBUG=layer suite viewport-tests examples/viewport >build/viewport-loader.log || {
    cat build/viewport-loader.log >&2
    exit 1
}
if ! grep -Eq 'Insert(ed)? device layer.*VK_LAYER_KHRONOS_validation' build/viewport-loader.log; then
    echo 'Khronos device validation layer was not loaded. See build/viewport-loader.log.' >&2
    exit 1
fi
echo 'Khronos validation layer active'
grep -E 'Presented |Finished ' build/viewport-loader.log

export ASAN_OPTIONS=detect_leaks=1:halt_on_error=1
if [[ $(uname -s) == Linux ]]; then
    lsan_build || exit 1
    lsan_sentinel || exit 1
fi
asan_suite asan tests -all-packages "${live[@]}" "${d3d9_live[@]}" "${d3d9_hints[@]}"
asan_suite asan-studio examples/studio
asan_suite asan-counter examples/counter
asan_suite asan-updates examples/updates
asan_suite asan-model examples/viewport/model -define:BIFROST_GPU=true
asan_suite asan-viewport examples/viewport
if [[ $dxvk == 1 ]]; then
    asan_suite asan-dxvk examples/d3d9 -define:BIFROST_D3D9_LIVE=true
    asan_suite asan-dxvk-model examples/d3d9/model -define:BIFROST_D3D9_LIVE=true
    asan_suite asan-dxvk-producer examples/d3d9/producer -define:BIFROST_D3D9_LIVE=true
fi
checked unit-coverage python3 tools/coverage.py --unit
coverage_args=()
if [[ $(uname -s) == Linux ]]; then coverage_args=(--visible-hints); fi
checked full-coverage python3 tools/coverage.py "${coverage_args[@]}"
finish_note

#!/usr/bin/env bats
#
# mac-flywheel local (mac-flywheel#116): a resume install turned the nightly
# timer back on with `enable --now` while the OLD update.sh was still deployed.
# The timer is Persistent=true, so a VM whose timer was off fired a catch-up run
# of the old update code at once. A timer the user turned off (disabled or
# masked) now stays off: finalize refreshes its unit files and leaves it alone,
# and the acfs.nightly module neither reads "off" as "not installed" nor starts
# the timer before finalize has deployed the new update code.

setup() {
    PROJECT_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
    INSTALL_SH="$PROJECT_ROOT/install.sh"
    MANIFEST="$PROJECT_ROOT/acfs.manifest.yaml"

    eval "$(sed -n '/^configure_acfs_nightly_timer() {$/,/^}$/p' "$INSTALL_SH")"
    eval "$(sed -n '/^acfs_capture_nightly_timer_state() {$/,/^}$/p' "$INSTALL_SH")"
    [[ "$(type -t configure_acfs_nightly_timer)" == "function" ]]
    [[ "$(type -t acfs_capture_nightly_timer_state)" == "function" ]]
    ACFS_NIGHTLY_TIMER_PRIOR_STATE=""

    TEST_HOME="$(mktemp -d)"
    export HOME="$TEST_HOME"
    export ACFS_HOME="$HOME/.acfs"
    UNIT_DIR="$HOME/.config/systemd/user"
    TIMER_UNIT="$UNIT_DIR/acfs-nightly-update.timer"
    SERVICE_UNIT="$UNIT_DIR/acfs-nightly-update.service"
    SYSTEMCTL_LOG="$HOME/systemctl.log"
    : > "$SYSTEMCTL_LOG"

    mkdir -p "$ACFS_HOME/scripts/templates" "$HOME/bin"
    printf '[Timer]\nnew-timer\n' > "$ACFS_HOME/scripts/templates/acfs-nightly-update.timer"
    printf '[Service]\nnew-service\n' > "$ACFS_HOME/scripts/templates/acfs-nightly-update.service"
    printf '#!/bin/bash\n' > "$ACFS_HOME/scripts/nightly-update.sh"

    # A user systemd stand-in: enabled when a marker exists, masked when the unit
    # is a /dev/null link, disabled when only the unit file exists.
    cat > "$HOME/bin/systemctl" <<'FAKE'
#!/bin/bash
printf '%s\n' "$*" >> "$HOME/systemctl.log"
timer="$HOME/.config/systemd/user/acfs-nightly-update.timer"
[[ "$1" == "--user" ]] && shift
case "$1" in
    show-environment|daemon-reload) exit 0 ;;
    enable) touch "$HOME/timer-enabled"; exit 0 ;;
    is-enabled)
        if [[ -L "$timer" && "$(readlink "$timer")" == /dev/null ]]; then echo masked; exit 1; fi
        if [[ -e "$HOME/timer-enabled" ]]; then echo enabled; exit 0; fi
        if [[ -f "$timer" ]]; then echo disabled; exit 1; fi
        echo "Failed to get unit file state for acfs-nightly-update.timer: No such file or directory" >&2
        exit 1
        ;;
esac
exit 0
FAKE
    chmod +x "$HOME/bin/systemctl"
    export PATH="$HOME/bin:$PATH"

    run_as_target() { "$@"; }
    DETAILS=""
    log_detail() { DETAILS+="$*"$'\n'; }
    log_warn() { DETAILS+="WARN $*"$'\n'; }
    log_error() { DETAILS+="ERROR $*"$'\n'; }
}

teardown() {
    rm -rf "$TEST_HOME"
}

@test "a fresh install (no timer unit yet) installs and starts the timer" {
    configure_acfs_nightly_timer

    grep -qx -- '--user enable --now acfs-nightly-update.timer' "$SYSTEMCTL_LOG"
    grep -q 'new-timer' "$TIMER_UNIT"
    grep -q 'new-service' "$SERVICE_UNIT"
}

@test "an enabled timer is refreshed and kept on" {
    mkdir -p "$UNIT_DIR"
    printf 'old-timer\n' > "$TIMER_UNIT"
    touch "$HOME/timer-enabled"

    configure_acfs_nightly_timer

    grep -qx -- '--user enable --now acfs-nightly-update.timer' "$SYSTEMCTL_LOG"
    grep -q 'new-timer' "$TIMER_UNIT"
}

@test "a timer the user turned off gets new unit files and stays off (#116)" {
    mkdir -p "$UNIT_DIR"
    printf 'old-timer\n' > "$TIMER_UNIT"
    printf 'old-service\n' > "$SERVICE_UNIT"

    configure_acfs_nightly_timer

    run grep -c '^--user enable' "$SYSTEMCTL_LOG"
    [ "$output" = "0" ]
    [ ! -e "$HOME/timer-enabled" ]
    grep -q 'new-timer' "$TIMER_UNIT"
    grep -q 'new-service' "$SERVICE_UNIT"
    grep -qx -- '--user daemon-reload' "$SYSTEMCTL_LOG"
    [[ "$DETAILS" == *"left off"* ]]
}

@test "a masked timer stays masked and is never enabled (#116)" {
    mkdir -p "$UNIT_DIR"
    ln -s /dev/null "$TIMER_UNIT"

    configure_acfs_nightly_timer

    run grep -c '^--user enable' "$SYSTEMCTL_LOG"
    [ "$output" = "0" ]
    [ -L "$TIMER_UNIT" ]
    [ "$(readlink "$TIMER_UNIT")" = "/dev/null" ]
    [[ "$DETAILS" == *"left off"* ]]
}

# The module block from the manifest, up to the next module.
nightly_module() {
    awk '/^  - id: acfs\.nightly$/{on=1; print; next} on && /^  - id: /{exit} on{print}' "$MANIFEST"
}

@test "acfs.nightly: a turned-off timer still counts as installed, so a resume skips the module (#116)" {
    local module=""
    module="$(nightly_module)"
    [[ -n "$module" ]]
    local check=""
    check="$(awk '/^    installed_check:$/{on=1; next} on && /^    [a-z_]+:/{exit} on{print}' <<< "$module")"
    [[ "$check" == *"acfs-nightly-update.timer"* ]]
    [[ "$check" != *"is-enabled"* ]]
}

@test "acfs.nightly: the module installs the unit files and never turns the timer on (#116)" {
    local module=""
    module="$(nightly_module)"
    [[ "$module" == *"systemctl --user daemon-reload"* ]]
    [[ "$module" != *"systemctl --user enable"* ]]
    [[ "$module" != *"is-enabled"* ]]
}

# What acfs.nightly's install steps do to the unit directory: copy both units (through a mask's /dev/null link).
module_copies_units() {
    mkdir -p "$UNIT_DIR"
    cat "$ACFS_HOME/scripts/templates/acfs-nightly-update.timer" > "$TIMER_UNIT"
    cat "$ACFS_HOME/scripts/templates/acfs-nightly-update.service" > "$SERVICE_UNIT"
}

@test "resume, real order: a timer turned off before finalize stays off after the module copies its units (#116)" {
    mkdir -p "$UNIT_DIR"
    printf 'old-timer\n' > "$TIMER_UNIT"

    acfs_capture_nightly_timer_state
    [ "$ACFS_NIGHTLY_TIMER_PRIOR_STATE" = "disabled" ]
    module_copies_units
    configure_acfs_nightly_timer

    run grep -c '^--user enable' "$SYSTEMCTL_LOG"
    [ "$output" = "0" ]
    [[ "$DETAILS" == *"left off"* ]]
}

@test "fresh install, real order: no timer before finalize, so it is turned on after the module copies its units" {
    acfs_capture_nightly_timer_state
    [ "$ACFS_NIGHTLY_TIMER_PRIOR_STATE" = "not-found" ]
    module_copies_units
    configure_acfs_nightly_timer

    grep -qx -- '--user enable --now acfs-nightly-update.timer' "$SYSTEMCTL_LOG"
}

@test "finalize records the timer's state before the generated acfs phase runs the modules (#116)" {
    local body="" capture_line="" phase_line=""
    body="$(sed -n '/^finalize() {$/,/^}$/p' "$INSTALL_SH")"
    capture_line="$(grep -n 'acfs_capture_nightly_timer_state' <<< "$body" | head -1 | cut -d: -f1)"
    phase_line="$(grep -n 'acfs_run_generated_category_phase "acfs"' <<< "$body" | head -1 | cut -d: -f1)"
    [[ -n "$capture_line" && -n "$phase_line" ]]
    [ "$capture_line" -lt "$phase_line" ]
}

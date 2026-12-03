#!/usr/bin/env bats

load '../test_helper'

setup() {
    common_setup
    source_lib "logging"
    source_lib "install_helpers"
    
    # Mock manifest data
    export ACFS_MANIFEST_INDEX_LOADED=true
    
    # We must unset arrays first to avoid "cannot assign to element of array" if re-declaring types?
    unset ACFS_MODULES_IN_ORDER ACFS_MODULE_PHASE ACFS_MODULE_DEFAULT ACFS_MODULE_CATEGORY ACFS_MODULE_DEPS ACFS_MODULE_TAGS
    
    ACFS_MODULES_IN_ORDER=("mod1" "mod2" "mod3")
    declare -gA ACFS_MODULE_PHASE=( ["mod1"]="1" ["mod2"]="2" ["mod3"]="3" )
    declare -gA ACFS_MODULE_DEFAULT=( ["mod1"]="1" ["mod2"]="1" ["mod3"]="0" )
    declare -gA ACFS_MODULE_CATEGORY=( ["mod1"]="base" ["mod2"]="lang" ["mod3"]="tools" )
    declare -gA ACFS_MODULE_DEPS=()
    declare -gA ACFS_MODULE_TAGS=()
    
    # Selection globals (reset)
    ONLY_MODULES=()
    ONLY_PHASES=()
    SKIP_MODULES=()
    SKIP_TAGS=()
    SKIP_CATEGORIES=()
    ACFS_SAVED_SELECTION_ACTIVE=false
    ACFS_SAVED_SELECTION_MODULES=()
    ACFS_SAVED_REQUESTED_MODULES=()
    
    # Stub sudo for run_as_target
    stub_command "sudo" "" 0
}

teardown() {
    common_teardown
}

use_spy_sudo() {
    spy_command "sudo"
    export ACFS_TEST_SUDO_BIN="$STUB_DIR/sudo"

    _acfs_system_binary_path() {
        local name="${1:-}"
        local candidate=""

        [[ -n "$name" ]] || return 1

        # mac-flywheel local fix (fork issue #1): as root, run_as_target
        # prefers runuser over sudo, which would bypass this spy and look up
        # the test's fixture users in the real NSS. Without runuser, root also
        # goes through the spy. Non-root runs never reach runuser here.
        [[ "$name" != "runuser" ]] || return 1

        if [[ "$name" == "sudo" && -n "${ACFS_TEST_SUDO_BIN:-}" && -x "$ACFS_TEST_SUDO_BIN" ]]; then
            printf '%s\n' "$ACFS_TEST_SUDO_BIN"
            return 0
        fi

        for candidate in \
            "/usr/bin/$name" \
            "/bin/$name" \
            "/usr/sbin/$name" \
            "/sbin/$name"
        do
            [[ -x "$candidate" ]] || continue
            printf '%s\n' "$candidate"
            return 0
        done

        return 1
    }
}

@test "system binary resolver excludes locally managed prefixes" {
    local resolver_body
    resolver_body="$(declare -f _acfs_system_binary_path)"

    [[ "$resolver_body" == *'/usr/bin/$name'* ]]
    [[ "$resolver_body" == *'/usr/sbin/$name'* ]]
    [[ "$resolver_body" != *'/usr/local/bin/$name'* ]]
    [[ "$resolver_body" != *'/usr/local/sbin/$name'* ]]
}

@test "acfs_flag_bool: parses boolean values" {
    export TEST_VAR="true"
    run acfs_flag_bool "TEST_VAR"
    assert_output "1"
    
    export TEST_VAR="False"
    run acfs_flag_bool "TEST_VAR"
    assert_output "0"
    
    export TEST_VAR="1"
    run acfs_flag_bool "TEST_VAR"
    assert_output "1"
    
    export TEST_VAR="invalid"
    run acfs_flag_bool "TEST_VAR"
    # Output contains warning
    assert_output --partial "Ignoring invalid"
}

@test "acfs_resolve_selection: default selection" {
    acfs_resolve_selection
    
    # mod1 (default=1) should be selected
    if [[ -z "${ACFS_EFFECTIVE_RUN[mod1]}" ]]; then fail "mod1 not selected"; fi
    # mod3 (default=0) should NOT be selected
    if [[ -n "${ACFS_EFFECTIVE_RUN[mod3]}" ]]; then fail "mod3 selected"; fi
}

@test "acfs_resolve_selection: --only module" {
    ONLY_MODULES=("mod3")
    acfs_resolve_selection
    
    if [[ -z "${ACFS_EFFECTIVE_RUN[mod3]}" ]]; then fail "mod3 not selected"; fi
    if [[ -n "${ACFS_EFFECTIVE_RUN[mod1]}" ]]; then fail "mod1 selected"; fi
}

@test "acfs_resolve_selection: --skip module" {
    SKIP_MODULES=("mod1")
    acfs_resolve_selection
    
    if [[ -n "${ACFS_EFFECTIVE_RUN[mod1]}" ]]; then fail "mod1 selected"; fi
    if [[ -z "${ACFS_EFFECTIVE_RUN[mod2]}" ]]; then fail "mod2 not selected"; fi
}

@test "acfs_resolve_selection: --only and --skip same module fails" {
    ONLY_MODULES=("mod1")
    SKIP_MODULES=("mod1")

    if acfs_resolve_selection 2>/dev/null; then
        fail "selection should fail when a directly requested module is also skipped"
    fi
}

@test "acfs_resolve_selection: --only-phase can skip a selected module" {
    ONLY_PHASES=("1")
    SKIP_MODULES=("mod1")

    acfs_resolve_selection

    if [[ -n "${ACFS_EFFECTIVE_RUN[mod1]}" ]]; then fail "mod1 selected"; fi
}

@test "acfs_resolve_selection: module and phase roots form a union with dependencies" {
    ONLY_MODULES=("mod1")
    ONLY_PHASES=("3")
    ACFS_MODULE_DEPS["mod3"]="mod2"

    acfs_resolve_selection

    assert_equal "${ACFS_EFFECTIVE_PLAN[*]}" "mod1 mod2 mod3"
    assert_equal "${ACFS_PLAN_REASON[mod1]}" "explicitly requested"
    assert_equal "${ACFS_PLAN_REASON[mod2]}" "dependency of mod3"
    assert_equal "${ACFS_PLAN_REASON[mod3]}" "phase 3"
}

@test "acfs_resolve_selection: explicit module reason wins when a phase overlaps" {
    ONLY_MODULES=("mod3")
    ONLY_PHASES=("3")

    acfs_resolve_selection

    assert_equal "${ACFS_EFFECTIVE_PLAN[*]}" "mod3"
    assert_equal "${ACFS_PLAN_REASON[mod3]}" "explicitly requested"
}

@test "acfs_resolve_selection: mixed roots validate phases and dependency conflicts" {
    ONLY_MODULES=("mod1")
    ONLY_PHASES=("999")
    if acfs_resolve_selection 2>/dev/null; then
        fail "an explicit module must not hide an invalid phase"
    fi

    ONLY_PHASES=("3")
    ACFS_MODULE_DEPS["mod3"]="mod2"
    SKIP_MODULES=("mod2")
    if acfs_resolve_selection 2>/dev/null; then
        fail "phase dependencies must not bypass an explicit skip"
    fi
}

@test "acfs_resolve_selection: mixed roots allow phase exclusions but reject explicit conflicts" {
    ONLY_MODULES=("mod1")
    ONLY_PHASES=("2" "3")
    SKIP_MODULES=("mod3")

    acfs_resolve_selection
    assert_equal "${ACFS_EFFECTIVE_PLAN[*]}" "mod1 mod2"

    SKIP_MODULES=("mod1")
    if acfs_resolve_selection 2>/dev/null; then
        fail "an explicit module must not also be skipped"
    fi
}

@test "acfs_resolve_selection: saved selection excludes defaults and retains required roots" {
    ACFS_SAVED_SELECTION_ACTIVE=true
    ACFS_SAVED_SELECTION_MODULES=("mod1" "mod3")
    ACFS_SAVED_REQUESTED_MODULES=("mod3")

    acfs_resolve_selection

    assert_equal "${ACFS_EFFECTIVE_PLAN[*]}" "mod1 mod3"
    assert_equal "${ACFS_PLAN_REASON[mod1]}" "saved installation"
    assert_equal "${ACFS_PLAN_REASON[mod3]}" "explicitly requested"
    acfs_module_explicitly_selected mod3
    ! acfs_module_explicitly_selected mod1
    acfs_selection_filters_active
}

@test "acfs_resolve_selection: saved incidental modules remain optional" {
    ACFS_SAVED_SELECTION_ACTIVE=true
    ACFS_SAVED_SELECTION_MODULES=("mod3")

    acfs_resolve_selection

    assert_equal "${ACFS_EFFECTIVE_PLAN[*]}" "mod3"
    ! acfs_module_explicitly_selected mod3
}

@test "acfs_resolve_selection: invalid saved scope never falls back to defaults" {
    ACFS_SAVED_SELECTION_ACTIVE=true
    if acfs_resolve_selection 2>/dev/null; then
        fail "empty saved scope must not select defaults"
    fi
    ACFS_SAVED_SELECTION_MODULES=("missing")
    if acfs_resolve_selection 2>/dev/null; then
        fail "unknown saved module must not be ignored"
    fi
    ACFS_SAVED_SELECTION_MODULES=("mod1")
    ACFS_SAVED_REQUESTED_MODULES=("mod3")
    if acfs_resolve_selection 2>/dev/null; then
        fail "a required root must belong to saved scope"
    fi
}

@test "acfs_resolve_selection: deliberate module selection overrides the saved implicit default" {
    ACFS_SAVED_SELECTION_ACTIVE=true
    ACFS_SAVED_SELECTION_MODULES=("mod3")
    ACFS_SAVED_REQUESTED_MODULES=("mod3")
    ONLY_MODULES=("mod2")

    acfs_resolve_selection

    assert_equal "${ACFS_EFFECTIVE_PLAN[*]}" "mod2"
    assert_equal "${ACFS_PLAN_REASON[mod2]}" "explicitly requested"
}

@test "acfs_resolve_selection: saved scope retains dependency closure and skip conflicts" {
    ACFS_SAVED_SELECTION_ACTIVE=true
    ACFS_SAVED_SELECTION_MODULES=("mod3")
    ACFS_MODULE_DEPS["mod3"]="mod1"

    acfs_resolve_selection
    assert_equal "${ACFS_EFFECTIVE_PLAN[*]}" "mod1 mod3"
    assert_equal "${ACFS_PLAN_REASON[mod1]}" "dependency of mod3"

    SKIP_MODULES=("mod1")
    if acfs_resolve_selection 2>/dev/null; then
        fail "saved scope must not bypass dependency conflicts"
    fi
}

@test "run_as_current_shell: executes command" {
    run run_as_current_shell "echo 'hello world'"
    assert_success
    assert_output "hello world"
}

@test "run_as_target_shell: calls run_as_target" {
    # Override function
    run_as_target() {
        echo "run_as_target called with: $*"
    }
    
    local out
    out=$(run_as_target_shell "echo test")
    
    # Check key parts instead of exact string to avoid expansion hell.
    # The shell source must be a fixed wrapper; command data is passed as $1.
    if [[ "$out" != *"run_as_target called with: "* ]]; then
        fail "Did not call run_as_target with env-backed bash path"
    fi
    if [[ "$out" != *" ACFS_BASH_BIN="* ]]; then
        fail "Did not pass bash path as env data"
    fi
    if [[ "$out" != *"/bash -c "* ]]; then
        fail "Did not call bash -c"
    fi
    if [[ "$out" != *'_acfs_primary_bin="${ACFS_BIN_DIR:-$HOME/.local/bin}"'* ]]; then
        fail "Did not compute primary bin from runtime HOME"
    fi
    if [[ "$out" != *'export PATH="${_acfs_primary_bin}:$HOME/.local/bin:$HOME/.acfs/bin:$HOME/.cargo/bin:$HOME/.bun/bin:$HOME/.atuin/bin:$HOME/go/bin:$PATH"'* ]]; then
        fail "Did not export user tool PATH"
    fi
    if [[ "$out" != *'eval "$1" _ echo test'* ]]; then
        fail "Did not pass command as argv data"
    fi
}

@test "run_as_current_shell: treats ACFS_BIN_DIR as inert PATH data" {
    local marker="$BATS_TEST_TMPDIR/current-shell-path-injection"
    export ACFS_BIN_DIR="\$(printf pwn > '$marker')"

    run run_as_current_shell "printf 'ok\n'"
    assert_success
    assert_output "ok"
    [[ ! -e "$marker" ]] || fail "ACFS_BIN_DIR command substitution executed"
}

@test "run_as_current_shell: resolves HOME-relative tool paths" {
    export HOME="$BATS_TEST_TMPDIR/home"
    export PATH="/usr/bin:/bin"
    mkdir -p "$HOME/.cargo/bin"
    cat > "$HOME/.cargo/bin/acfs-home-path-tool" <<'EOF'
#!/usr/bin/env bash
printf 'home-path-ok\n'
EOF
    chmod +x "$HOME/.cargo/bin/acfs-home-path-tool"

    run run_as_current_shell "acfs-home-path-tool"
    # mac-flywheel local fix (fork issue #1): a root shell deliberately gets
    # the privileged, system-only PATH (_run_shell_with_strict_mode), so a
    # HOME tool must NOT resolve there. Assert each identity's contract.
    if [[ "$EUID" -eq 0 ]]; then
        assert_failure 127
        refute_output --partial "home-path-ok"
        return 0
    fi
    assert_success
    assert_output "home-path-ok"
}

@test "run_as_current_shell stdin mode treats ACFS_BIN_DIR as inert PATH data" {
    local marker="$BATS_TEST_TMPDIR/current-shell-stdin-path-injection"
    local out
    export ACFS_BIN_DIR="\$(printf pwn > '$marker')"

    out="$(printf "printf 'ok\\n'\n" | run_as_current_shell)"
    [[ "$out" == "ok" ]] || fail "Expected ok, got: $out"
    [[ ! -e "$marker" ]] || fail "ACFS_BIN_DIR command substitution executed"
}

@test "run_as_target_shell: treats ACFS_BIN_DIR as inert PATH data" {
    local marker="$BATS_TEST_TMPDIR/target-shell-path-injection"
    export ACFS_BIN_DIR="\$(printf pwn > '$marker')"

    run_as_target() {
        "$@"
    }

    run run_as_target_shell "printf 'ok\n'"
    assert_success
    assert_output "ok"
    [[ ! -e "$marker" ]] || fail "ACFS_BIN_DIR command substitution executed"
}

@test "run_as_root_shell: sudo path passes command as argv and keeps ACFS_BIN_DIR inert" {
    [[ "$EUID" -ne 0 ]] || skip "sudo path is bypassed when tests run as root"

    local marker="$BATS_TEST_TMPDIR/root-shell-path-injection"
    local fake_sudo="$BATS_TEST_TMPDIR/fake-sudo"
    export CAPTURE_FILE="$BATS_TEST_TMPDIR/root-shell-sudo-argv.txt"
    export ACFS_BIN_DIR="\$(printf pwn > '$marker')"
    export FAKE_DISCOVERED_SUDO="$fake_sudo"

    cat > "$fake_sudo" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$CAPTURE_FILE"
if [[ "${1:-}" == "-n" ]]; then
    shift
fi
exec "$@"
EOF
    chmod +x "$fake_sudo"

    _acfs_system_binary_path() {
        case "${1:-}" in
            sudo) printf '%s\n' "$FAKE_DISCOVERED_SUDO" ;;
            env) printf '/usr/bin/env\n' ;;
            bash) printf '/bin/bash\n' ;;
            *) return 1 ;;
        esac
    }

    run run_as_root_shell "printf 'root-ok\n'"
    assert_success
    assert_output "root-ok"
    [[ ! -e "$marker" ]] || fail "ACFS_BIN_DIR command substitution executed"

    local -a argv=()
    mapfile -t argv < "$CAPTURE_FILE"
    local wrapper=""
    local command_arg=""
    local idx
    [[ "${argv[0]:-}" == "-n" ]] || fail "Expected noninteractive sudo (-n), got: ${argv[*]}"
    for idx in "${!argv[@]}"; do
        if [[ "${argv[$idx]}" == "-c" ]]; then
            wrapper="${argv[$((idx + 1))]:-}"
            command_arg="${argv[$((idx + 3))]:-}"
            break
        fi
    done

    [[ "$wrapper" == *'eval "$1"'* ]] || fail "Expected sudo shell wrapper to eval argv command, got: $wrapper"
    [[ "$wrapper" == *'export PATH="/usr/sbin:/usr/bin:/sbin:/bin"'* ]] || fail "Expected a system-only root PATH, got: $wrapper"
    [[ "$wrapper" != *'_acfs_primary_bin'* ]] || fail "Root wrapper included target-user PATH setup: $wrapper"
    [[ "$wrapper" != *"root-ok"* ]] || fail "Command was embedded in sudo shell wrapper: $wrapper"
    [[ "$command_arg" == "printf 'root-ok\n'" ]] || fail "Expected command as argv data, got: $command_arg"
}

@test "run_as_root_shell: sudo stdin path is noninteractive" {
    [[ "$EUID" -ne 0 ]] || skip "sudo path is bypassed when tests run as root"

    local fake_sudo="$BATS_TEST_TMPDIR/fake-sudo-stdin"
    local out
    export CAPTURE_FILE="$BATS_TEST_TMPDIR/root-shell-sudo-stdin-argv.txt"
    export FAKE_DISCOVERED_SUDO="$fake_sudo"

    cat > "$fake_sudo" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$CAPTURE_FILE"
if [[ "${1:-}" == "-n" ]]; then
    shift
fi
exec "$@"
EOF
    chmod +x "$fake_sudo"

    _acfs_system_binary_path() {
        case "${1:-}" in
            sudo) printf '%s\n' "$FAKE_DISCOVERED_SUDO" ;;
            env) printf '/usr/bin/env\n' ;;
            bash) printf '/bin/bash\n' ;;
            *) return 1 ;;
        esac
    }

    out="$(printf "printf 'stdin-ok\\n'\n" | run_as_root_shell)"
    [[ "$out" == "stdin-ok" ]] || fail "Expected stdin-ok, got: $out"

    local -a argv=()
    mapfile -t argv < "$CAPTURE_FILE"
    [[ "${argv[0]:-}" == "-n" ]] || fail "Expected noninteractive sudo (-n), got: ${argv[*]}"
}

@test "run_as_root_shell: discovered sudo path is noninteractive" {
    [[ "$EUID" -ne 0 ]] || skip "sudo path is bypassed when tests run as root"

    local fake_sudo="$BATS_TEST_TMPDIR/fake-discovered-sudo"
    local inherited_sudo="$BATS_TEST_TMPDIR/inherited-sudo"
    local inherited_sudo_marker="$BATS_TEST_TMPDIR/inherited-sudo-ran"
    export CAPTURE_FILE="$BATS_TEST_TMPDIR/root-shell-discovered-sudo-argv.txt"
    export FAKE_DISCOVERED_SUDO="$fake_sudo"
    export INHERITED_SUDO_MARKER="$inherited_sudo_marker"
    export SUDO="$inherited_sudo"

    cat > "$fake_sudo" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$CAPTURE_FILE"
if [[ "${1:-}" == "-n" ]]; then
    shift
fi
exec "$@"
EOF
    chmod +x "$fake_sudo"
    cat > "$inherited_sudo" <<'EOF'
#!/usr/bin/env bash
printf 'unexpected\n' > "$INHERITED_SUDO_MARKER"
exit 99
EOF
    chmod +x "$inherited_sudo"

    _acfs_system_binary_path() {
        case "${1:-}" in
            sudo) printf '%s\n' "$FAKE_DISCOVERED_SUDO" ;;
            env) printf '/usr/bin/env\n' ;;
            bash) printf '/bin/bash\n' ;;
            *) return 1 ;;
        esac
    }

    run run_as_root_shell "printf 'discovered-ok\n'"
    assert_success
    assert_output "discovered-ok"
    [[ ! -e "$inherited_sudo_marker" ]] || fail "run_as_root_shell trusted inherited SUDO"

    local -a argv=()
    mapfile -t argv < "$CAPTURE_FILE"
    [[ "${argv[0]:-}" == "-n" ]] || fail "Expected noninteractive sudo (-n), got: ${argv[*]}"
}

@test "run_as_target_shell stdin mode treats ACFS_BIN_DIR as inert PATH data" {
    local marker="$BATS_TEST_TMPDIR/target-shell-stdin-path-injection"
    local out
    export ACFS_BIN_DIR="\$(printf pwn > '$marker')"

    run_as_target() {
        "$@"
    }

    out="$(printf "printf 'ok\\n'\n" | run_as_target_shell)"
    [[ "$out" == "ok" ]] || fail "Expected ok, got: $out"
    [[ ! -e "$marker" ]] || fail "ACFS_BIN_DIR command substitution executed"
}

@test "run_as_target: extends PATH for target-user non-login shells" {
    export TARGET_USER="testuser"
    export TARGET_HOME="/home/testuser"
    export ACFS_BIN_DIR="/home/testuser/.local/bin"

    _acfs_getent_passwd_entry() {
        if [[ "${1:-}" == "testuser" ]]; then
            printf 'testuser:x:1000:1000::/home/testuser:/bin/bash\n'
            return 0
        fi
        return 1
    }

    use_spy_sudo

    run run_as_target env
    assert_success

    local captured
    captured="$(cat "$STUB_DIR/sudo.log")"
    [[ "$captured" == *"PATH=/home/testuser/.local/bin:/home/testuser/.local/bin:/home/testuser/.acfs/bin:/home/testuser/.cargo/bin:/home/testuser/.bun/bin:/home/testuser/.atuin/bin:/home/testuser/go/bin:"* ]] \
        || fail "Expected run_as_target to extend PATH for target-user bins, got: $captured"
}

@test "run_as_target: target-user PATH includes /usr/local/bin even when the caller PATH is OS-only (#386)" {
    export TARGET_USER="testuser"
    export TARGET_HOME="/home/testuser"
    export ACFS_BIN_DIR="/home/testuser/.local/bin"

    _acfs_getent_passwd_entry() {
        if [[ "${1:-}" == "testuser" ]]; then
            printf 'testuser:x:1000:1000::/home/testuser:/bin/bash\n'
            return 0
        fi
        return 1
    }

    use_spy_sudo

    # install.sh sanitizes its own PATH to the OS-owned directories before
    # any module runs; verify steps such as stack.slb's `slb --help` must
    # still find binaries that upstream installers place in /usr/local/bin.
    local captured
    PATH="/usr/sbin:/usr/bin:/sbin:/bin" run run_as_target env
    assert_success
    captured="$(cat "$STUB_DIR/sudo.log")"
    [[ "$captured" == *"/home/testuser/go/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/snap/bin:/usr/sbin:/usr/bin:/sbin:/bin "* ]] \
        || fail "Expected the system prefix (with /usr/local/bin) before the inherited PATH, got: $captured"
}

@test "run_as_target_runner clears ambient startup hooks and ACFS context" {
    local current_user
    local current_home
    local startup_hook="$BATS_TEST_TMPDIR/bash-env-hook"
    local startup_marker="$BATS_TEST_TMPDIR/bash-env-ran"
    local verified_script="$BATS_TEST_TMPDIR/verified-installer.sh"

    current_user="$(command id -un)"
    current_home="$(_acfs_resolve_target_home "$current_user")"
    export TARGET_USER="$current_user"
    export TARGET_HOME="$current_home"
    export BASH_ENV="$startup_hook"
    export ENV="$startup_hook"
    export ACFS_RAW="https://attacker.invalid/source"
    export ACFS_REF="attacker-ref"
    export ACFS_BIN_DIR="$BATS_TEST_TMPDIR/poisoned-bin"
    mkdir -p "$ACFS_BIN_DIR"

    cat > "$startup_hook" <<EOF
printf 'executed\n' > '$startup_marker'
EOF
    cat > "$verified_script" <<'EOF'
printf 'path=%s\n' "$PATH"
printf 'ru=%s\n' "${RU_NON_INTERACTIVE:-missing}"
printf 'bash_env=%s\n' "${BASH_ENV:-missing}"
printf 'acfs_raw=%s\n' "${ACFS_RAW:-missing}"
EOF

    run run_as_target_runner env RU_NON_INTERACTIVE=1 bash "$verified_script"
    assert_success
    # Fixed PATH = sudo secure_path: root-owned system prefixes only (no
    # caller entries, no user-writable dirs), but /usr/local/{s,}bin present
    # so an installer's `command -v` sees what `make install` produced (#386).
    assert_output --partial "path=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/snap/bin"
    assert_output --partial "ru=1"
    assert_output --partial "bash_env=missing"
    assert_output --partial "acfs_raw=missing"
    [[ ! -e "$startup_marker" ]] || fail "BASH_ENV executed before the verified installer"
}

# mac-flywheel local fix: run from stdin (as ACFS runs every verified installer), br's installer downloads
# install.sh from main and execs it, replacing the verified, frozen bytes (br.sh:62-92). Its own opt-out,
# BR_INSTALLER_SELF_REEXEC=1, keeps the verified script running.
# mac-flywheel local: per-installer environment pins live in one table, security.sh ACFS_INSTALLER_PIN_ENV,
# which both install.sh and `acfs update` load before running any installer.
@test "mac-flywheel: the installer pin table is well-formed" {
    source "$PROJECT_ROOT/scripts/lib/security.sh"
    [[ "$(declare -p ACFS_INSTALLER_PIN_ENV 2>/dev/null)" == "declare -A"* ]] || fail "ACFS_INSTALLER_PIN_ENV is not an associative array"
    local tool line names
    for tool in "${!ACFS_INSTALLER_PIN_ENV[@]}"; do
        names=":"
        while IFS= read -r line; do
            [[ "$line" =~ ^([A-Za-z_][A-Za-z0-9_]*)=[^[:space:]]+$ ]] || fail "$tool: malformed pin '$line'"
            [[ "$names" != *":${BASH_REMATCH[1]}:"* ]] || fail "$tool: ${BASH_REMATCH[1]} pinned twice"
            names+="${BASH_REMATCH[1]}:"
        done <<< "${ACFS_INSTALLER_PIN_ENV[$tool]}"
    done
    [[ "$(acfs_installer_pin_env br)" == "BR_INSTALLER_SELF_REEXEC=1" ]] || fail "br pin missing"
    [[ "$(acfs_installer_pin_env ru)" == *"RU_INSTALLER_NO_SELF_REFRESH=1"* ]] || fail "ru pin missing"
    [[ -z "$(acfs_installer_pin_env no_such_tool)" ]] || fail "an unknown tool has pins"
}

@test "mac-flywheel: the clean runner allows exactly the pinned assignments (both allow-list copies)" {
    local home="$BATS_TEST_TMPDIR/home" good bad
    mkdir -p "$home"
    source "$PROJECT_ROOT/scripts/lib/security.sh"
    for good in "BR_INSTALLER_SELF_REEXEC=1" "RU_INSTALLER_NO_SELF_REFRESH=1"; do
        _acfs_clean_runner_env_allowed "$home" "$good" || fail "install_helpers.sh refuses pinned $good"
        (
            eval "$(sed -n '/^_acfs_clean_runner_env_allowed() {$/,/^}/p' "$PROJECT_ROOT/install.sh")"
            _acfs_clean_runner_env_allowed "$home" "$good"
        ) || fail "install.sh refuses pinned $good"
    done
    for bad in "BR_INSTALLER_SELF_REEXEC=0" "BR_INSTALLER_SELF_REEXEC=" "BR_INSTALLER_URL=https://example.invalid/i.sh" \
        "RU_INSTALLER_NO_SELF_REFRESH=0" "BR_INSTALLER_BRANCH=main"; do
        ! _acfs_clean_runner_env_allowed "$home" "$bad" || fail "install_helpers.sh allows $bad"
        ! (
            eval "$(sed -n '/^_acfs_clean_runner_env_allowed() {$/,/^}/p' "$PROJECT_ROOT/install.sh")"
            _acfs_clean_runner_env_allowed "$home" "$bad"
        ) || fail "install.sh allows $bad"
    done
    # Table-driven, not a static exception: without the table, a pinned value is refused too.
    unset -f acfs_installer_pin_env_allowed
    unset ACFS_INSTALLER_PIN_ENV
    ! _acfs_clean_runner_env_allowed "$home" "BR_INSTALLER_SELF_REEXEC=1" || fail "allowed without the pin table"
}

@test "mac-flywheel: _acfs_installer_runner_env merges the call site's assignment with the tool's pins" {
    source "$PROJECT_ROOT/scripts/lib/security.sh"
    eval "$(sed -n '/^_acfs_installer_runner_env() {$/,/^}/p' "$PROJECT_ROOT/install.sh")"
    declare -F _acfs_installer_runner_env >/dev/null || fail "_acfs_installer_runner_env not found in install.sh"

    run _acfs_installer_runner_env ru "RU_NON_INTERACTIVE=1"
    assert_success
    assert_output "$(printf 'RU_NON_INTERACTIVE=1\nRU_INSTALLER_NO_SELF_REFRESH=1\nRU_VERSION=1.7.0')"

    run _acfs_installer_runner_env br ""
    assert_success
    assert_output "BR_INSTALLER_SELF_REEXEC=1"

    run _acfs_installer_runner_env atuin "ATUIN_NO_MODIFY_PATH=1"
    assert_success
    assert_output "ATUIN_NO_MODIFY_PATH=1"

    run _acfs_installer_runner_env xf ""
    assert_success
    assert_output ""

    # A variable set twice (call site and pin) is refused, as is a malformed assignment.
    run _acfs_installer_runner_env br "BR_INSTALLER_SELF_REEXEC=1"
    assert_failure
    run _acfs_installer_runner_env xf "A B=1"
    assert_failure

    # The verified runner uses it.
    run grep -F '_acfs_installer_runner_env "$tool" "$runner_env_assignment"' "$PROJECT_ROOT/install.sh"
    assert_success
}

@test "mac-flywheel: BR_INSTALLER_SELF_REEXEC=1 reaches the installer through the clean runner" {
    local current_user verified_script="$BATS_TEST_TMPDIR/verified-installer.sh"
    source "$PROJECT_ROOT/scripts/lib/security.sh"   # the pin table allows it
    current_user="$(command id -un)"
    export TARGET_USER="$current_user"
    export TARGET_HOME="$(_acfs_resolve_target_home "$current_user")"
    printf 'printf "reexec=%%s\\n" "${BR_INSTALLER_SELF_REEXEC:-missing}"\n' > "$verified_script"
    run run_as_target_runner env BR_INSTALLER_SELF_REEXEC=1 bash "$verified_script"
    assert_success
    assert_output --partial "reexec=1"
}

@test "mac-flywheel: br's self re-exec opt-out comes from the pin table, not the call sites" {
    # Set twice it would be a duplicate the runner refuses, so the call sites must not repeat it.
    run grep -F 'acfs_run_verified_upstream_script_as_target "br" "bash"' "$PROJECT_ROOT/install.sh"
    assert_success
    run grep -F 'BR_INSTALLER_SELF_REEXEC=1' "$PROJECT_ROOT/install.sh"
    assert_failure
    run grep -E 'update_run_verified_installer br$' "$PROJECT_ROOT/scripts/lib/update.sh"
    assert_success
    run grep -F 'BR_INSTALLER_SELF_REEXEC=1' "$PROJECT_ROOT/scripts/lib/update.sh"
    assert_failure
    run grep -F '[br]="BR_INSTALLER_SELF_REEXEC=1"' "$PROJECT_ROOT/scripts/lib/security.sh"
    assert_success
}

# mac-flywheel local, phase 2 step 3: version pins passed as installer arguments (security.sh
# ACFS_INSTALLER_PIN_ARGS), put BEFORE the call site's own arguments.
_mf_args_with_pins() { # tool args... -> one merged arg per line, empty args shown as <empty>
    local a out
    out="$(acfs_installer_args_with_pins "$@" | while IFS= read -r -d '' a; do printf '%s\n' "${a:-<empty>}"; done; exit "${PIPESTATUS[0]}")" || return $?
    printf '%s\n' "$out"
}

@test "mac-flywheel: the installer argument pin table is well-formed" {
    source "$PROJECT_ROOT/scripts/lib/security.sh"
    [[ "$(declare -p ACFS_INSTALLER_PIN_ARGS 2>/dev/null)" == "declare -A"* ]] || fail "ACFS_INSTALLER_PIN_ARGS is not an associative array"
    local tool line
    for tool in "${!ACFS_INSTALLER_PIN_ARGS[@]}"; do
        [[ -n "${KNOWN_INSTALLERS[$tool]:-}" ]] || fail "$tool has argument pins but no installer"
        while IFS= read -r line; do
            [[ -n "$line" && "$line" != *[[:space:]]* ]] || fail "$tool: empty or whitespace-bearing pinned argument '$line'"
        done <<< "${ACFS_INSTALLER_PIN_ARGS[$tool]}"
    done
    # ntm and caam silently ignore `--version vX` as two arguments; only the `=` form pins them.
    [[ "${ACFS_INSTALLER_PIN_ARGS[ntm]}" == --version=v* ]] || fail "ntm must use --version=vX"
    [[ "${ACFS_INSTALLER_PIN_ARGS[caam]}" == --version=v* ]] || fail "caam must use --version=vX"
    # pcr's --version prints and exits without installing; it must never be pinned that way.
    [[ -z "${ACFS_INSTALLER_PIN_ARGS[pcr]:-}" ]] || fail "pcr must not get argument pins"
    # dsr installs main by default; its last release is incompatible with the frozen installer (e2e 20261116-005708).
    [[ -z "${ACFS_INSTALLER_PIN_ARGS[dsr]:-}" ]] || fail "dsr must not get a release --version pin"
}

@test "mac-flywheel: sbh is pinned to the release the last passing e2e installed (v0.7.16)" {
    source "$PROJECT_ROOT/scripts/lib/security.sh"
    # step 5: sbh shipped v0.7.13-v0.7.16 in four days, so an unpinned "latest" made two e2e runs differ.
    [[ "${ACFS_INSTALLER_PIN_ARGS[sbh]:-}" == $'--version\nv0.7.16' ]] || fail "sbh pin: '${ACFS_INSTALLER_PIN_ARGS[sbh]:-<none>}'"
    run _mf_args_with_pins sbh
    assert_success
    assert_output $'--version\nv0.7.16'
}

@test "mac-flywheel: acfs_installer_args_with_pins puts pins first and keeps every call-site argument" {
    source "$PROJECT_ROOT/scripts/lib/security.sh"
    ACFS_INSTALLER_PIN_ARGS=( [demo]=$'--version\nv1.2.3' [demo_eq]="--version=v9" )

    run _mf_args_with_pins demo --easy-mode --verify
    assert_success
    assert_output "$(printf -- '--version\nv1.2.3\n--easy-mode\n--verify')"

    # Pins go before a call site's `--`, so an installer that stops parsing there still sees them.
    run _mf_args_with_pins demo -- --skip-cass
    assert_success
    assert_output "$(printf -- '--version\nv1.2.3\n--\n--skip-cass')"

    # No pins: the call site's arguments pass through exactly, including empty ones and spaces.
    run _mf_args_with_pins nopins "" "a b" --x
    assert_success
    assert_output "$(printf -- '<empty>\na b\n--x')"

    # A flag set by both the call site and a pin is refused, in either spelling.
    run _mf_args_with_pins demo --version v2
    assert_failure
    run _mf_args_with_pins demo --version=v2
    assert_failure
    run _mf_args_with_pins demo_eq --version v2
    assert_failure
}

# mac-flywheel local, phase 2 step 4: dsr's installer clones a branch by name (default main) and hardcodes its
# repo, so no knob can pin a commit. A reviewed vendored copy clones the dsr fork at a frozen tag instead.
@test "mac-flywheel: dsr installs from a frozen tag on the dsr fork (vendored installer)" {
    local copy="$PROJECT_ROOT/vendor/installers/dsr.sh" url sha
    [[ -f "$copy" ]] || fail "no vendored dsr installer"
    url="$(awk '$0=="  dsr:"{getline; print}' "$PROJECT_ROOT/checksums.yaml" | sed -E 's/.*url: "//; s/"$//')"
    [[ "$url" =~ ^https://raw\.githubusercontent\.com/tkfor21/agentic_coding_flywheel_setup/[0-9a-f]{40}/vendor/installers/dsr\.sh$ ]] \
        || fail "checksums.yaml dsr URL is not the vendored copy at a commit: $url"
    sha="$(awk '$0=="  dsr:"{getline; getline; print}' "$PROJECT_ROOT/checksums.yaml" | grep -o '[0-9a-f]\{64\}')"
    [[ "$(sha256sum "$copy" | cut -d' ' -f1)" == "$sha" ]] || fail "vendored dsr.sh doesn't match its checksums.yaml hash"
    run grep -E '^OWNER="tkfor21"$' "$copy"
    assert_success
    run grep -F 'CLONE_REFS+=("mf-725df35a")' "$copy"
    assert_success
    run grep -F 'CLONE_REFS+=("main")' "$copy"
    assert_failure
    [[ -z "${ACFS_INSTALLER_PIN_ARGS[dsr]:-}" ]] || fail "dsr must not also get a --version pin"
    # A tag can be moved, so the clone must also be checked against the exact reviewed commit.
    run grep -F 'DSR_PINNED_SHA="725df35a88cd1a9df0f95c2922b8a792f0bf4460"' "$copy"
    assert_success
    run grep -F 'rev-parse HEAD 2>/dev/null)" = "$DSR_PINNED_SHA"' "$copy"
    assert_success
}

# mac-flywheel local, phase 2 step 4: mdwb has no releases; its installer clones the default branch (or pulls main)
# and always installs its own uv 0.13.0 over ACFS's (#60). A reviewed vendored copy clones a frozen fork tag and
# keeps an existing uv.
@test "mac-flywheel: mdwb installs a frozen fork tag and keeps ACFS's uv (vendored installer)" {
    local copy="$PROJECT_ROOT/vendor/installers/mdwb.sh" url sha
    [[ -f "$copy" ]] || fail "no vendored mdwb installer"
    url="$(awk '$0=="  mdwb:"{getline; print}' "$PROJECT_ROOT/checksums.yaml" | sed -E 's/.*url: "//; s/"$//')"
    [[ "$url" =~ ^https://raw\.githubusercontent\.com/tkfor21/agentic_coding_flywheel_setup/[0-9a-f]{40}/vendor/installers/mdwb\.sh$ ]] \
        || fail "checksums.yaml mdwb URL is not the vendored copy at a commit: $url"
    sha="$(awk '$0=="  mdwb:"{getline; getline; print}' "$PROJECT_ROOT/checksums.yaml" | grep -o '[0-9a-f]\{64\}')"
    [[ "$(sha256sum "$copy" | cut -d' ' -f1)" == "$sha" ]] || fail "vendored mdwb.sh doesn't match its checksums.yaml hash"
    run grep -F 'https://github.com/tkfor21/markdown_web_browser.git' "$copy"
    assert_success
    run grep -F 'MDWB_PINNED_REF="mf-28edccfe"' "$copy"
    assert_success
    run grep -F 'clone --branch "$MDWB_PINNED_REF"' "$copy"
    assert_success
    run grep -F 'pull --ff-only origin main' "$copy"
    assert_failure
    # ACFS's clean runner PATH has no ~/.local/bin, so install_uv must look there before deciding uv is missing
    # (otherwise it installs its 0.13.0 over ACFS's uv; seen in e2e 20261116-014851). The PATH export has to be
    # the function's first statement, before its `command_exists uv` check.
    local first_stmt
    first_stmt="$(sed -n '/^install_uv() {$/,/^}/p' "$copy" | grep -v -E '^\s*#|^install_uv\(\) \{$|^\s*$' | head -1)"
    [[ "$first_stmt" == *'export PATH="$HOME/.local/bin:'* ]] || fail "install_uv doesn't look in ~/.local/bin first: $first_stmt"
    # A tag can be moved, so the checkout must also be checked against the exact reviewed commit.
    run grep -F 'MDWB_PINNED_SHA="28edccfede2d09b0e94146bc612f7a4dc41792c2"' "$copy"
    assert_success
    run grep -F '"$(git rev-parse HEAD)" != "$MDWB_PINNED_SHA"' "$copy"
    assert_success
}

# mac-flywheel local, phase 2 step 4 (the rest): bv, slb and jfp always resolve their latest release, ohmyzsh clones
# master's tip, and antigravity reads a "latest" manifest. Each now installs from a reviewed vendored copy that names a
# fixed release, commit, or manifest.
_mf_vendored_entry_ok() { # tool -> fails unless checksums.yaml points at vendor/installers/<tool>.sh at a commit and the hash matches
    local tool="$1" copy url sha
    copy="$PROJECT_ROOT/vendor/installers/$tool.sh"
    [[ -f "$copy" ]] || { echo "no vendored $tool installer"; return 1; }
    url="$(awk -v t="  $tool:" '$0==t{getline; print}' "$PROJECT_ROOT/checksums.yaml" | sed -E 's/.*url: "//; s/"$//')"
    [[ "$url" =~ ^https://raw\.githubusercontent\.com/tkfor21/agentic_coding_flywheel_setup/[0-9a-f]{40}/vendor/installers/$tool\.sh$ ]] \
        || { echo "$tool URL is not the vendored copy at a commit: $url"; return 1; }
    sha="$(awk -v t="  $tool:" '$0==t{getline; getline; print}' "$PROJECT_ROOT/checksums.yaml" | grep -o '[0-9a-f]\{64\}')"
    [[ "$(sha256sum "$copy" | cut -d' ' -f1)" == "$sha" ]] || { echo "vendored $tool.sh doesn't match its hash"; return 1; }
}

@test "mac-flywheel: bv, slb and jfp install a fixed release (vendored installers)" {
    local t
    for t in bv slb jfp; do
        run _mf_vendored_entry_ok "$t"
        assert_success
    done
    run grep -F 'releases/tags/${BV_PINNED_TAG}' "$PROJECT_ROOT/vendor/installers/bv.sh"
    assert_success
    run grep -F 'BV_PINNED_TAG="v0.26.0"' "$PROJECT_ROOT/vendor/installers/bv.sh"
    assert_success
    run grep -F 'releases/latest' "$PROJECT_ROOT/vendor/installers/bv.sh"
    assert_failure
    run grep -F 'VERSION="v0.6.0"' "$PROJECT_ROOT/vendor/installers/slb.sh"
    assert_success
    run grep -F 'releases/download/v1.0.3' "$PROJECT_ROOT/vendor/installers/jfp.sh"
    assert_success
    run grep -F 'releases/latest' "$PROJECT_ROOT/vendor/installers/jfp.sh"
    assert_failure
}

@test "mac-flywheel: sbh installs a fixed release and never builds from source (vendored installer)" {
    local copy="$PROJECT_ROOT/vendor/installers/sbh.sh"
    run _mf_vendored_entry_ok sbh
    assert_success
    # The default is the pinned release, and it agrees with the argument pin table.
    run grep -Fx 'VERSION="v0.7.16"' "$copy"
    assert_success
    source "$PROJECT_ROOT/scripts/lib/security.sh"
    [[ "${ACFS_INSTALLER_PIN_ARGS[sbh]}" == $'--version\nv0.7.16' ]] || fail "pin table and vendored default disagree"
    # The original falls back to `cargo install --git` (sbh's main) when no prebuilt asset is found, e.g. after a
    # rate-limited API call. The copy fails instead, and refuses "latest".
    run grep -F 'cargo install --git' "$copy"
    assert_failure
    run bash "$copy" --version latest --dry-run --quiet
    assert_failure
    assert_output --partial "Refusing"
}

@test "mac-flywheel: br installs a fixed release and never falls back to a source build (vendored installer)" {
    local copy="$PROJECT_ROOT/vendor/installers/br.sh"
    run _mf_vendored_entry_ok br
    assert_success
    # The default is the pinned release (not inherited from the environment), and it agrees with the pin table.
    run grep -Fx 'VERSION="v0.7.6"' "$copy"
    assert_success
    source "$PROJECT_ROOT/scripts/lib/security.sh"
    [[ "${ACFS_INSTALLER_PIN_ARGS[br]:-}" == $'--version\nv0.7.6' ]] || fail "br pin: '${ACFS_INSTALLER_PIN_ARGS[br]:-<none>}'"
    # The original builds from source when the download fails or no version resolves, and the tag's
    # rust-toolchain.toml pulls nightly-2026-08-31 (Joel: never prerelease). The copy fails instead.
    ! grep -F 'Binary download failed, building from source' "$copy" || fail "download failure still builds from source"
    ! grep -F 'No release version found, building from source' "$copy" || fail "no version still builds from source"
    run bash "$copy" --version latest
    assert_failure
    assert_output --partial "Refusing"
}

@test "mac-flywheel: xf installs a fixed release and never falls back to a source build (vendored installer)" {
    local copy="$PROJECT_ROOT/vendor/installers/xf.sh"
    run _mf_vendored_entry_ok xf
    assert_success
    run grep -Fx 'VERSION="v0.4.3"' "$copy"
    assert_success
    source "$PROJECT_ROOT/scripts/lib/security.sh"
    [[ "${ACFS_INSTALLER_PIN_ARGS[xf]:-}" == $'--version\nv0.4.3' ]] || fail "xf pin: '${ACFS_INSTALLER_PIN_ARGS[xf]:-<none>}'"
    # ACFS passes --easy-mode, under which the original builds from source after a failed download or with no prebuilt
    # artifact: it pipes the live sh.rustup.rs into sh with a nightly default toolchain, and clones main if the tag
    # clone fails. The copy fails instead.
    ! grep -F 'falling back to build-from-source' "$copy" || fail "an automatic source build remains"
    run bash "$copy" --version latest --easy-mode --no-gum
    assert_failure
    assert_output --partial "Refusing"
}

@test "mac-flywheel: pt installs a fixed release and never reaches main or a source build (vendored installer)" {
    local copy="$PROJECT_ROOT/vendor/installers/pt.sh"
    run _mf_vendored_entry_ok pt
    assert_success
    run grep -Fx 'VERSION="2.3.0"' "$copy"
    assert_success
    source "$PROJECT_ROOT/scripts/lib/security.sh"
    [[ "${ACFS_INSTALLER_PIN_ARGS[pt]:-}" == $'--version\n2.3.0' ]] || fail "pt pin: '${ACFS_INSTALLER_PIN_ARGS[pt]:-<none>}'"
    # The original re-executes main's live install.sh when stdin is a pipe, takes main's pt wrapper as a last download
    # fallback, and builds from source when the pt-core download fails. The copy does none of these.
    ! grep -F 'exec bash <(fetch_stdout' "$copy" || fail "the self-refresh from main remains"
    ! grep -E '^ *"\$\{RAW_URL\}/pt"$' "$copy" || fail "main's pt wrapper is still a download fallback"
    ! grep -F 'falling back to source build' "$copy" || fail "an automatic source build remains"
    ! grep -F 'will fall back to source' "$copy" || fail "an automatic source build remains"
    run bash "$copy" --version latest --no-gum
    assert_failure
    assert_output --partial "Refusing"
}

@test "mac-flywheel: rch installs a fixed release and never falls back to a source build (vendored installer)" {
    local copy="$PROJECT_ROOT/vendor/installers/rch.sh"
    run _mf_vendored_entry_ok rch
    assert_success
    # rch takes its version only from $VERSION (it has no --version flag), so the pin is an environment pin.
    run grep -Fx 'VERSION="${VERSION:-2.1.36}"' "$copy"
    assert_success
    source "$PROJECT_ROOT/scripts/lib/security.sh"
    [[ "${ACFS_INSTALLER_PIN_ENV[rch]:-}" == "VERSION=2.1.36" ]] || fail "rch env pin: '${ACFS_INSTALLER_PIN_ENV[rch]:-<none>}'"
    [[ -z "${ACFS_INSTALLER_PIN_ARGS[rch]:-}" ]] || fail "rch has no --version flag; an argument pin would make it exit 1"
    # Five download/unpack failures fall back to clone_and_build_from_source, whose tag's rust-toolchain.toml pulls
    # nightly-2026-08-31. The copy's clone_and_build_from_source fails before cloning or touching rustup.
    run bash -c "$(sed -n '/^clone_and_build_from_source() {$/,/^}/p' "$copy"); die() { echo \"\$*\" >&2; exit 1; }; installer_release_tag() { echo v2.1.36; }; command_exists() { return 0; }; clone_and_build_from_source"
    assert_failure
    assert_output --partial "refusing to build from source"
    VERSION=latest run bash "$copy" --no-gum
    assert_failure
    assert_output --partial "Refusing"
}

@test "mac-flywheel: ru is pinned to 1.7.0 through the environment, with self-refresh still off" {
    # ru's installer reads its version only from $RU_VERSION; without it, it installs releases/latest. With it, it
    # installs exactly that release and requires its checksum (no fallback), so no vendored copy is needed.
    source "$PROJECT_ROOT/scripts/lib/security.sh"
    [[ "$(acfs_installer_pin_env ru)" == $'RU_INSTALLER_NO_SELF_REFRESH=1\nRU_VERSION=1.7.0' ]] \
        || fail "ru env pins: '$(acfs_installer_pin_env ru)'"
    [[ -z "${ACFS_INSTALLER_PIN_ARGS[ru]:-}" ]] || fail "ru takes no version argument"
    acfs_installer_pin_env_allowed "RU_VERSION=1.7.0" || fail "the clean runner must allow RU_VERSION=1.7.0"
    ! acfs_installer_pin_env_allowed "RU_UNSAFE_MAIN=1" || fail "the clean runner must never allow RU_UNSAFE_MAIN"
}

@test "mac-flywheel: apr is pinned to 1.4.1 and installs no dependencies (environment pins)" {
    # Without APR_VERSION, apr's installer downloads apr from its main branch; with it, that release's asset. Its
    # dependency step would `npm install -g @steipete/oracle` (newest) and fetch gum's newest release; APR_NO_DEPS=1
    # turns that off (Joel, 2026-11-16: keep today's state, no Oracle).
    source "$PROJECT_ROOT/scripts/lib/security.sh"
    [[ "$(acfs_installer_pin_env apr)" == $'APR_VERSION=1.4.1\nAPR_NO_DEPS=1' ]] || fail "apr env pins: '$(acfs_installer_pin_env apr)'"
    [[ -z "${ACFS_INSTALLER_PIN_ARGS[apr]:-}" ]] || fail "apr takes no version argument"
    ! acfs_installer_pin_env_allowed "APR_SKIP_VERIFY=1" || fail "the clean runner must never allow APR_SKIP_VERIFY"
}

@test "mac-flywheel: casr installs a fixed release and never takes the latest release's skill (vendored installer)" {
    local copy="$PROJECT_ROOT/vendor/installers/casr.sh"
    run _mf_vendored_entry_ok casr
    assert_success
    run grep -Fx 'VERSION="v0.4.1"' "$copy"
    assert_success
    source "$PROJECT_ROOT/scripts/lib/security.sh"
    [[ "${ACFS_INSTALLER_PIN_ARGS[casr]:-}" == $'--version\nv0.4.1' ]] || fail "casr pin: '${ACFS_INSTALLER_PIN_ARGS[casr]:-<none>}'"
    # v0.4.1 ships no skill.tar.gz, so the original falls back to releases/latest's skill: today none exists and the
    # frozen inline skill is written, but the next release that ships one would change what every install gets.
    ! grep -F 'releases/latest/download/skill.tar.gz' "$copy" || fail "the latest release's skill is still a fallback"
    run bash "$copy" --version latest --no-gum
    assert_failure
    assert_output --partial "Refusing"
}

@test "mac-flywheel: fmd installs a fixed release, never a latest alias or a source build (vendored installer)" {
    local copy="$PROJECT_ROOT/vendor/installers/fmd.sh"
    run _mf_vendored_entry_ok fmd
    assert_success
    run grep -Fx 'VERSION="v0.7.0"' "$copy"
    assert_success
    source "$PROJECT_ROOT/scripts/lib/security.sh"
    [[ "${ACFS_INSTALLER_PIN_ARGS[fmd]:-}" == $'--version\nv0.7.0' ]] || fail "fmd pin: '${ACFS_INSTALLER_PIN_ARGS[fmd]:-<none>}'"
    # Even with --version, the original's download list ends with releases/latest aliases (tier 3), then builds from
    # source (tier 4), whose tag clone falls back to cloning main. An unknown platform also switches to a source build.
    ! grep -F 'releases/latest/download/${BINARY_NAME}' "$copy" || fail "a releases/latest download alias remains"
    ! grep -F 'falling back to build-from-source' "$copy" || fail "the tier 4 source build remains"
    ! grep -F 'will build from source"; FROM_SOURCE=1' "$copy" || fail "the unknown-platform source build remains"
    run bash "$copy" --version latest --no-gum
    assert_failure
    assert_output --partial "Refusing"
}

@test "mac-flywheel: FrankenSearch is pinned to v1.12.3 in every resolver, which never look up releases" {
    # ACFS resolves fsfs's version itself (stack.sh, update.sh, and the generated install_stack.sh) and hands the
    # installer --version/--artifact-url/--checksum. Upstream picked the newest release with a lite checksum.
    run sed -n 's/^ACFS_FSFS_PINNED_VERSION="\(.*\)"$/\1/p' "$PROJECT_ROOT/scripts/lib/security.sh"
    assert_output "v1.12.3"
    local f
    for f in "$PROJECT_ROOT/scripts/lib/stack.sh" "$PROJECT_ROOT/scripts/lib/update.sh" \
        "$PROJECT_ROOT/scripts/generated/install_stack.sh" "$PROJECT_ROOT/packages/manifest/src/generate.ts"; do
        run grep -E 'frankensearch/releases\?per_page|frankensearch/releases/latest' "$f"
        assert_failure
    done
    run grep -F 'ACFS_FSFS_PINNED_VERSION' "$PROJECT_ROOT/scripts/generated/install_stack.sh"
    assert_success
}

@test "mac-flywheel: fsfs's installer never builds from source on its own (vendored installer)" {
    local copy="$PROJECT_ROOT/vendor/installers/fsfs.sh"
    run _mf_vendored_entry_ok fsfs
    assert_success
    run grep -Fx 'VERSION="v1.12.3"' "$copy"
    assert_success
    run sed -n 's/^ACFS_FSFS_PINNED_VERSION="\(.*\)"$/\1/p' "$PROJECT_ROOT/scripts/lib/security.sh"
    assert_output "v1.12.3"
    # The original builds from source (clone + Rust nightly, 15-20 minutes) after a failed download, even with
    # --artifact-url, and when no prebuilt target exists. The copy fails instead.
    ! grep -F 'FROM_SOURCE=1' "$copy" | grep -v -E '^\s*--from-source\)' | grep -q . || fail "an automatic source build remains: $(grep -n 'FROM_SOURCE=1' "$copy")"
    run bash "$copy" --version latest --no-gum
    assert_failure
    assert_output --partial "Refusing"
}

@test "mac-flywheel: pi installs a fixed release, never main's skill or a source build (vendored installer)" {
    local copy="$PROJECT_ROOT/vendor/installers/pi.sh"
    run _mf_vendored_entry_ok pi
    assert_success
    run grep -Fx 'VERSION="v0.8.0"' "$copy"
    assert_success
    source "$PROJECT_ROOT/scripts/lib/security.sh"
    [[ "${ACFS_INSTALLER_PIN_ARGS[pi]:-}" == $'--version\nv0.8.0' ]] || fail "pi pin: '${ACFS_INSTALLER_PIN_ARGS[pi]:-<none>}'"
    # The original takes the agent skill from main when the pinned tag's fetch fails, and builds from source (the tag's
    # toolchain file pulls nightly-2026-08-31) after a failed download, a glibc mismatch, or on an unknown platform.
    ! grep -F 'refs+=("main")' "$copy" || fail "main is still an agent-skill source"
    ! grep -F 'falling back to source build' "$copy" || fail "the download-failure source build remains"
    ! grep -F 'Falling back to building pi from source' "$copy" || fail "the glibc source build remains"
    ! grep -F 'switching to --from-source' "$copy" || fail "the unknown-platform source build remains"
    run bash "$copy" --version latest --no-gum
    assert_failure
    assert_output --partial "Refusing"
}

@test "mac-flywheel: srps pins ananicy-cpp, the CachyOS rules and sysmoni (vendored installer)" {
    # srps compiled ananicy-cpp (a root daemon) from GitLab's moving default branch, cloned the CachyOS rules' moving
    # master (also in its srps-pull-rules helper), and took sysmoni-go from releases/latest with a Go source fallback.
    local copy="$PROJECT_ROOT/vendor/installers/srps.sh"
    run _mf_vendored_entry_ok srps
    assert_success
    run grep -E '^SRPS_ANANICY_CPP_COMMIT="[0-9a-f]{40}"$' "$copy"
    assert_success
    run grep -Fx 'SRPS_ANANICY_RULES_COMMIT="03ef03fbf7e834385377432ccecaedd32e3414bb"' "$copy"
    assert_success
    # No unpinned clone of either repository remains, including in the generated srps-pull-rules helper.
    ! grep -E 'git clone[^|]*(ananicy-cpp|ananicy-rules)' "$copy" || fail "an unpinned ananicy clone remains"
    run grep -c -F '03ef03fbf7e834385377432ccecaedd32e3414bb' "$copy"
    [[ "$output" -ge 3 ]] || fail "the rules commit must pin the install clone and srps-pull-rules ($output)"
    # sysmoni: the pinned release, never main/latest, never a Go source build.
    run grep -Fx '    local ref="${SRPS_SYSMONI_REF:-v1.4.3}"' "$copy"
    assert_success
    ! grep -F 'releases/latest' "$copy" || fail "a releases/latest lookup remains"
    ! grep -F 'will try to build from source' "$copy" || fail "the sysmoni Go source build remains"
    source "$PROJECT_ROOT/scripts/lib/security.sh"
    [[ "$(acfs_installer_pin_env srps)" == "SRPS_SYSMONI_REF=v1.4.3" ]] || fail "srps env pin: '$(acfs_installer_pin_env srps)'"
}

# mac-flywheel local (mac-flywheel#104): srps started ananicy-cpp with `enable --now` and then an immediate `restart`,
# killing the first instance before it released its named mutex (/dev/shm/AnanicyCppMutex). Every later start then
# exited "Ananicy Cpp is already running!" until systemd's start limit (acfs-local, 2026-11-17).
_mf_srps_start_fixture() { # $1 = pgrep result (0: a process exists, 1: none)
    SRPS_LOG="$BATS_TEST_TMPDIR/srps.log"
    : > "$SRPS_LOG"
    export SRPS_ANANICY_MUTEX="$BATS_TEST_TMPDIR/AnanicyCppMutex"
    : > "$SRPS_ANANICY_MUTEX"
    eval "$(sed -n '/^srps_start_ananicy_service() {$/,/^}/p' "$PROJECT_ROOT/vendor/installers/srps.sh")"
    declare -F srps_start_ananicy_service >/dev/null || fail "srps_start_ananicy_service not found"
    PGREP_RC="$1"
    sudo() { echo "sudo $*" >> "$SRPS_LOG"; [[ "$1" == rm ]] && command rm -f -- "${@: -1}"; return 0; }
    systemctl() { echo "systemctl $*" >> "$SRPS_LOG"; return 1; }
    pgrep() { return "$PGREP_RC"; }
    srps_service_stable() { SRPS_SERVICE_NRESTARTS="NRestarts=0"; return 0; }
    die() { echo "die $*" >> "$SRPS_LOG"; return 1; }
    print_info() { :; }
    print_warning() { :; }
}

@test "mac-flywheel: srps starts ananicy-cpp once (stop, then start), never start-then-restart" {
    _mf_srps_start_fixture 1
    run srps_start_ananicy_service
    assert_success
    ! grep -q 'enable --now' "$SRPS_LOG" || fail "enable --now still starts it before the restart: $(cat "$SRPS_LOG")"
    ! grep -q 'systemctl restart' "$SRPS_LOG" || fail "an immediate restart remains: $(cat "$SRPS_LOG")"
    grep -qx 'sudo systemctl enable ananicy-cpp' "$SRPS_LOG" || fail "not enabled: $(cat "$SRPS_LOG")"
    [[ "$(grep -n 'systemctl stop ananicy-cpp' "$SRPS_LOG" | cut -d: -f1)" -lt "$(grep -n 'systemctl start ananicy-cpp' "$SRPS_LOG" | cut -d: -f1)" ]] \
        || fail "expected stop before start: $(cat "$SRPS_LOG")"
    [[ "$(grep -c 'systemctl start ananicy-cpp' "$SRPS_LOG")" -eq 1 ]] || fail "started more than once: $(cat "$SRPS_LOG")"
}

@test "mac-flywheel: srps removes a stale ananicy-cpp mutex only when no ananicy-cpp process is running" {
    _mf_srps_start_fixture 1
    run srps_start_ananicy_service
    assert_success
    [[ ! -e "$SRPS_ANANICY_MUTEX" ]] || fail "the stale mutex was left behind"
    [[ "$(grep -n "rm -f -- $SRPS_ANANICY_MUTEX" "$SRPS_LOG" | cut -d: -f1)" -lt "$(grep -n 'systemctl start ananicy-cpp' "$SRPS_LOG" | cut -d: -f1)" ]] \
        || fail "expected the mutex removed before the start: $(cat "$SRPS_LOG")"

    _mf_srps_start_fixture 0
    run srps_start_ananicy_service
    assert_success
    [[ -e "$SRPS_ANANICY_MUTEX" ]] || fail "removed the mutex while an ananicy-cpp process exists"
}

@test "mac-flywheel: upstream's acfs update Node maintenance installs only the pinned Node" {
    # Upstream af8d3095 added update_nvm_and_node: it resolved nvm's `node` (latest) or the old default alias with
    # `nvm version-remote` and set the default to `node`. It must install and default to the pinned version.
    local update="$PROJECT_ROOT/scripts/lib/update.sh"
    run grep -F 'pinned_node="$(update_pinned_node_version)" || return 1' "$update"
    assert_success
    run grep -F 'selector="v$2"' "$update"
    assert_success
    run grep -F "acfs-nvm \"\$approved_version\" \"\$pinned_node\"" "$update"
    assert_success
    run grep -F 'nvm alias default "$desired_version"' "$update"
    assert_success
}

@test "mac-flywheel: MCP Agent Mail installs v0.3.40 on every path, never the installer's latest" {
    # The reviewed installer (b9df0023, upstream's newer one, frozen at a commit) resolves releases/latest unless given
    # --version. stack.sh uses the standard verified runner (the pin table applies); install.sh and update.sh run the
    # installer inline, so they apply the same pins explicitly. update's release-reuse contract only accepts the moving
    # refs/heads/main URL, so for the frozen URL it never supplies a version.
    source "$PROJECT_ROOT/scripts/lib/security.sh"
    [[ "${ACFS_INSTALLER_PIN_ARGS[mcp_agent_mail]:-}" == $'--version\nv0.3.40' ]] \
        || fail "mcp_agent_mail pin: '${ACFS_INSTALLER_PIN_ARGS[mcp_agent_mail]:-<none>}'"
    run grep -F 'acfs_installer_args_with_pins "$tool" --dest "$target_dir" --yes' "$PROJECT_ROOT/install.sh"
    assert_success
    run grep -F 'done < <(acfs_installer_args_with_pins "$tool")' "$PROJECT_ROOT/scripts/lib/update.sh"
    assert_success
    run grep -E 'mcp_agent_mail_rust/[0-9a-f]{40}/install\.sh' "$PROJECT_ROOT/checksums.yaml"
    assert_success
}

@test "mac-flywheel: ohmyzsh installs a fixed, verified commit (vendored installer)" {
    local copy="$PROJECT_ROOT/vendor/installers/ohmyzsh.sh"
    run _mf_vendored_entry_ok ohmyzsh
    assert_success
    run grep -F 'OMZ_PINNED_SHA="6010fb6260f359e71d99ba25f05f9215809b3ed2"' "$copy"
    assert_success
    run grep -F 'git fetch --depth=1 origin "$OMZ_PINNED_SHA"' "$copy"
    assert_success
    run grep -F '[ "$(git rev-parse HEAD)" = "$OMZ_PINNED_SHA" ]' "$copy"
    assert_success
    run grep -F 'origin/$BRANCH"' "$copy"
    assert_failure
}

@test "mac-flywheel: antigravity installs a recorded 1.5.9 manifest, not the latest one (vendored installer)" {
    local copy="$PROJECT_ROOT/vendor/installers/antigravity.sh"
    run _mf_vendored_entry_ok antigravity
    assert_success
    run grep -F '"version":"1.5.9"' "$copy"
    assert_success
    run grep -F 'https://storage.googleapis.com/antigravity-public/antigravity-cli/1.5.9-4515810895593472/linux-arm/cli_linux_arm64.tar.gz' "$copy"
    assert_success
    run grep -F '16c632a09b81f598f7652bc11180861f9d2ee4408ffa161dadc83b2010de7a9cd055e97b4b46cd01903e35c0e8bf21d8262462ba7c5f168cc6dada9ac3d522c0' "$copy"
    assert_success
    # mac-flywheel#126: the LAN server is x86-64, so the same 1.5.9 build is recorded for linux_amd64 too.
    run grep -F 'https://storage.googleapis.com/antigravity-public/antigravity-cli/1.5.9-4515810895593472/linux-x64/cli_linux_x64.tar.gz' "$copy"
    assert_success
    run grep -F 'd01eb13ba7750eed18907f1ae8860864371e0ad9064415e8d033d22b4bd7b9b4e4c7f962058520b452d67db1c33163d9a889d55a7dffa159596ec6cd91a87b79' "$copy"
    assert_success
    run grep -E 'manifest_json=\$\(fetch_manifest' "$copy"
    assert_failure
}

# mac-flywheel local: Node is pinned to one exact, stable release (security.sh ACFS_NODE_PINNED_VERSION). Never `nvm install
# node` ("latest"), never a prerelease: Node's index listed v27.0.0-alpha first from 2026-11-12 and acfs-local ended up on it.
_mf_pinned_node() { sed -n 's/^ACFS_NODE_PINNED_VERSION="\(.*\)"$/\1/p' "$PROJECT_ROOT/scripts/lib/security.sh"; }
_mf_load_node_helpers() {
    log_error() { echo "log_error $*" >&2; }
    local f
    for f in _acfs_pinned_node_version _target_has_nvm_node _target_pinned_nvm_node_bin; do
        eval "$(sed -n "/^${f}() {$/,/^}/p" "$PROJECT_ROOT/install.sh")"
        declare -F "$f" >/dev/null || fail "$f not found in install.sh"
    done
}

@test "mac-flywheel: Node is pinned to one exact, stable release" {
    run _mf_pinned_node
    assert_output "26.13.1"
}

@test "mac-flywheel: _acfs_pinned_node_version refuses prereleases, aliases and partial versions" {
    _mf_load_node_helpers
    local bad
    for bad in "27.0.0-alpha.0.1.0" "26.14.0-rc.1" "27.0.0-nightly20261112" "v26.13.1" "node" "lts/*" "26.13" ""; do
        ACFS_NODE_PINNED_VERSION="$bad"
        run _acfs_pinned_node_version
        assert_failure
        assert_output --partial "Refusing Node version"
    done
    ACFS_NODE_PINNED_VERSION="26.13.1"
    run _acfs_pinned_node_version
    assert_success
    assert_output "26.13.1"
}

@test "mac-flywheel: the Node helpers see only the pinned version, never a newer alpha" {
    _mf_load_node_helpers
    TARGET_HOME="$BATS_TEST_TMPDIR/home"
    ACFS_NODE_PINNED_VERSION="26.13.1"
    local alpha="$TARGET_HOME/.nvm/versions/node/v27.0.0-alpha.0.1.0/bin" pinned="$TARGET_HOME/.nvm/versions/node/v26.13.1/bin"
    mkdir -p "$alpha"
    printf '#!/bin/sh\necho v27.0.0-alpha.0.1.0\n' > "$alpha/node"; chmod +x "$alpha/node"
    # Only an alpha installed: no acceptable Node.
    run _target_has_nvm_node
    assert_failure
    run _target_pinned_nvm_node_bin
    assert_failure
    # With the pinned version beside the newer alpha: the pinned one, not the alpha.
    mkdir -p "$pinned"
    printf '#!/bin/sh\necho v26.13.1\n' > "$pinned/node"; chmod +x "$pinned/node"
    run _target_has_nvm_node
    assert_success
    run _target_pinned_nvm_node_bin
    assert_success
    assert_output "$pinned"
}

@test "mac-flywheel: install and update install the pinned Node, never nvm's 'node' (latest)" {
    local f
    for f in "$PROJECT_ROOT/install.sh" "$PROJECT_ROOT/scripts/lib/update.sh"; do
        run grep -E 'nvm (install|alias default) node' "$f"
        assert_failure
    done
    run grep -F 'nvm install "$1"' "$PROJECT_ROOT/install.sh"
    assert_success
    run grep -F 'nvm install "$node_version"' "$PROJECT_ROOT/scripts/lib/update.sh"
    assert_success
    run grep -F '_target_latest_nvm_node_bin' "$PROJECT_ROOT/install.sh"
    assert_failure
    # The manifest (source of the generated installers) installs the same pinned version, and nothing generated
    # installs nvm's `node` alias or picks the newest installed Node.
    local pinned
    pinned="$(_mf_pinned_node)"
    run grep -F "nvm install $pinned" "$PROJECT_ROOT/acfs.manifest.yaml"
    assert_success
    for f in "$PROJECT_ROOT/acfs.manifest.yaml" "$PROJECT_ROOT"/scripts/generated/*.sh; do
        run grep -E 'nvm (install|alias default) node|versions/node/\*/bin/node" \| sort -Vr' "$f"
        assert_failure
    done
}

# mac-flywheel local: nvm's installer is pinned at v0.41.0. v0.40.1 carried CVE-2026-10796 (fixed in v0.40.5) and resolves
# `nvm install node` to Node's v27 alpha now that Node's index lists it first; v0.41.0 skips alphas (guest-verified).
# mac-flywheel local: Rust is pinned to one exact stable release (security.sh ACFS_RUST_PINNED_TOOLCHAIN), never the
# nightly channel ACFS used to install, and never a moving channel name (Joel, 2026-11-16: stable, no prerelease).
_mf_pinned_rust() { sed -n 's/^ACFS_RUST_PINNED_TOOLCHAIN="\(.*\)"$/\1/p' "$PROJECT_ROOT/scripts/lib/security.sh"; }

@test "mac-flywheel: Rust is pinned to one exact stable release" {
    run _mf_pinned_rust
    assert_output "1.100.0"
}

@test "mac-flywheel: _acfs_pinned_rust_toolchain refuses channels, prereleases, dated nightlies and partial versions" {
    log_error() { echo "log_error $*" >&2; }
    eval "$(sed -n '/^_acfs_pinned_rust_toolchain() {$/,/^}/p' "$PROJECT_ROOT/install.sh")"
    declare -F _acfs_pinned_rust_toolchain >/dev/null || fail "_acfs_pinned_rust_toolchain not found in install.sh"
    local bad
    for bad in "nightly" "stable" "beta" "nightly-2026-08-31" "1.101.0-beta.1" "1.100" "v1.100.0" ""; do
        ACFS_RUST_PINNED_TOOLCHAIN="$bad"
        run _acfs_pinned_rust_toolchain
        assert_failure
        assert_output --partial "Refusing Rust toolchain"
    done
    ACFS_RUST_PINNED_TOOLCHAIN="1.100.0"
    run _acfs_pinned_rust_toolchain
    assert_success
    assert_output "1.100.0"
}

@test "mac-flywheel: install, the manifest and the generated installers install the pinned Rust, never nightly" {
    local pinned f
    pinned="$(_mf_pinned_rust)"
    run grep -F -- '--default-toolchain "$rust_toolchain"' "$PROJECT_ROOT/install.sh"
    assert_success
    run grep -F -- "\"--default-toolchain\", \"$pinned\"" "$PROJECT_ROOT/acfs.manifest.yaml"
    assert_success
    for f in "$PROJECT_ROOT/install.sh" "$PROJECT_ROOT/acfs.manifest.yaml" "$PROJECT_ROOT"/scripts/generated/*.sh; do
        run grep -E -- "--default-toolchain[\"', ]+nightly|rustup show \| grep -q nightly" "$f"
        assert_failure
    done
    run grep -F -- "'--default-toolchain' '$pinned'" "$PROJECT_ROOT/scripts/generated/install_lang.sh"
    assert_success
}

# mac-flywheel local: ACFS's own ast-grep (cargo, ~/.cargo/bin) is pinned to one exact release (security.sh
# ACFS_AST_GREP_PINNED_VERSION; Joel, 2026-11-16: 0.51.2). An unversioned `cargo install ast-grep` takes the newest crate.
_mf_pinned_ast_grep() { sed -n 's/^ACFS_AST_GREP_PINNED_VERSION="\(.*\)"$/\1/p' "$PROJECT_ROOT/scripts/lib/security.sh"; }

@test "mac-flywheel: ast-grep is pinned to one exact release" {
    run _mf_pinned_ast_grep
    assert_output "0.51.2"
}

@test "mac-flywheel: _acfs_pinned_ast_grep_version refuses prereleases, partial versions and names" {
    log_error() { echo "log_error $*" >&2; }
    eval "$(sed -n '/^_acfs_pinned_ast_grep_version() {$/,/^}/p' "$PROJECT_ROOT/install.sh")"
    declare -F _acfs_pinned_ast_grep_version >/dev/null || fail "_acfs_pinned_ast_grep_version not found in install.sh"
    local bad
    for bad in "latest" "0.52.0-alpha.1" "0.51" "v0.51.2" "*" ""; do
        ACFS_AST_GREP_PINNED_VERSION="$bad"
        run _acfs_pinned_ast_grep_version
        assert_failure
        assert_output --partial "Refusing ast-grep version"
    done
    ACFS_AST_GREP_PINNED_VERSION="0.51.2"
    run _acfs_pinned_ast_grep_version
    assert_success
    assert_output "0.51.2"
}

@test "mac-flywheel: install, the manifest and the generated installers install the pinned ast-grep, never the newest" {
    local pinned f
    pinned="$(_mf_pinned_ast_grep)"
    run grep -F 'install ast-grep --version "$ast_grep_version" --locked' "$PROJECT_ROOT/install.sh"
    assert_success
    run grep -F "cargo install ast-grep --version $pinned --locked" "$PROJECT_ROOT/acfs.manifest.yaml"
    assert_success
    run grep -F "cargo install ast-grep --version $pinned --locked" "$PROJECT_ROOT/scripts/generated/install_tools.sh"
    assert_success
    for f in "$PROJECT_ROOT/install.sh" "$PROJECT_ROOT/acfs.manifest.yaml" "$PROJECT_ROOT"/scripts/generated/*.sh; do
        run grep -E 'install ast-grep --locked' "$f"
        assert_failure
    done
}

# mac-flywheel local (#69): Ubuntu's login package ships /usr/bin/sg (newgrp), so a PATH probe for that name is always
# true there. tools.ast_grep is installed when ACFS's cargo build is.
@test "mac-flywheel: tools.ast_grep's installed_check looks for ~/.cargo/bin/ast-grep, not sg on PATH" {
    local f
    run grep -F 'command: "test -x ~/.cargo/bin/ast-grep"' "$PROJECT_ROOT/acfs.manifest.yaml"
    assert_success
    run grep -F "['tools.ast_grep']='test -x ~/.cargo/bin/ast-grep'" "$PROJECT_ROOT/scripts/generated/manifest_index.sh"
    assert_success
    for f in "$PROJECT_ROOT/acfs.manifest.yaml" "$PROJECT_ROOT"/scripts/generated/*.sh; do
        run grep -E 'command -v sg\b' "$f"
        assert_failure
    done
}

# mac-flywheel local (#77): gum is gum's v2.0.2 release .deb, checked against its sha256 (GitHub's recorded asset
# digests), never Charm's apt repository, which serves its newest gum to every install. Joel, 2026-11-17: the installer's
# early bootstrap installs no gum; cli.modern installs the pinned one.
@test "mac-flywheel: install_gum_early installs nothing" {
    local log="$BATS_TEST_TMPDIR/early.log"
    : > "$log"
    eval "$(sed -n '/^install_gum_early() {$/,/^}/p' "$PROJECT_ROOT/install.sh")"
    declare -F install_gum_early >/dev/null || fail "install_gum_early not found in install.sh"
    acfs_early_system_binary_path() { [[ "$1" == gum ]] && return 1; echo "$1" >> "$log"; printf '/bin/false\n'; }
    acfs_early_sudo_binary_path() { echo sudo >> "$log"; printf '/bin/false\n'; }
    _acfs_os_release_field() { printf '24.04\n'; }
    ACFS_DISTRO_FAMILY=ubuntu DRY_RUN=false PRINT_MODE=false HAS_GUM=false
    install_gum_early
    [[ "$HAS_GUM" == false ]] || fail "HAS_GUM changed"
    [[ ! -s "$log" ]] || fail "install_gum_early looked up tools to install gum: $(cat "$log")"
}

_mf_load_pinned_gum() {
    eval "$(sed -n '/^acfs_install_pinned_gum_deb() {$/,/^}/p' "$PROJECT_ROOT/install.sh")"
    declare -F acfs_install_pinned_gum_deb >/dev/null || fail "acfs_install_pinned_gum_deb not found in install.sh"
    GUM_LOG="$BATS_TEST_TMPDIR/gum.log"
    : > "$GUM_LOG"
    SUDO=""
    log_detail() { :; }
    log_warn() { echo "warn $*" >> "$GUM_LOG"; }
    acfs_early_system_binary_path() { command -v "$1"; }
    acfs_download_file_and_verify_sha256() { echo "download $1 $3" >> "$GUM_LOG"; : > "$2"; }
    apt-get() { echo "apt-get $*" >> "$GUM_LOG"; }
}

@test "mac-flywheel: acfs_install_pinned_gum_deb installs gum v2.0.2's release .deb for arm64 and amd64 by sha256" {
    _mf_load_pinned_gum
    dpkg() { printf 'arm64\n'; }
    run acfs_install_pinned_gum_deb
    assert_success
    grep -qx 'download https://github.com/charmbracelet/gum/releases/download/v2.0.2/gum_2.0.2_arm64.deb 1e15dd7f82ee175cdd850c674f8c7025c16b263ffc13a3fb5142518e0445dfb7' "$GUM_LOG" \
        || fail "arm64 not pinned: $(cat "$GUM_LOG")"
    grep -qE '^apt-get -o DPkg::Lock::Timeout=120 install -y /.*/gum_2\.0\.2_arm64\.deb$' "$GUM_LOG" || fail "not installed from the .deb: $(cat "$GUM_LOG")"
    : > "$GUM_LOG"
    dpkg() { printf 'amd64\n'; }
    run acfs_install_pinned_gum_deb
    assert_success
    grep -qx 'download https://github.com/charmbracelet/gum/releases/download/v2.0.2/gum_2.0.2_amd64.deb 9aad8600d9d280d91544439f35db4c9583cc0201bb718ac6afcc0f4989ea945b' "$GUM_LOG" \
        || fail "amd64 not pinned: $(cat "$GUM_LOG")"
}

@test "mac-flywheel: acfs_install_pinned_gum_deb installs nothing on another architecture or a failed download" {
    _mf_load_pinned_gum
    dpkg() { printf 'riscv64\n'; }
    run acfs_install_pinned_gum_deb
    assert_failure
    ! grep -qE '^(download|apt-get)' "$GUM_LOG" || fail "acted on riscv64: $(cat "$GUM_LOG")"
    dpkg() { printf 'arm64\n'; }
    acfs_download_file_and_verify_sha256() { echo "download $1 $3" >> "$GUM_LOG"; return 1; }
    run acfs_install_pinned_gum_deb
    assert_failure
    ! grep -q '^apt-get' "$GUM_LOG" || fail "installed after a failed download: $(cat "$GUM_LOG")"
}

@test "mac-flywheel: nothing installs gum from Charm's apt repository or the newest gum" {
    local f body
    for f in "$PROJECT_ROOT/install.sh" "$PROJECT_ROOT"/scripts/lib/*.sh "$PROJECT_ROOT"/scripts/generated/*.sh "$PROJECT_ROOT/acfs.manifest.yaml"; do
        run grep -nF 'repo.charm.sh' "$f"
        assert_failure
        run grep -nF 'charmbracelet/gum@latest' "$f"
        assert_failure
    done
    body="$(sed -n '/^install_cli_tools_legacy_modern() {$/,/^}/p' "$PROJECT_ROOT/install.sh")"
    grep -qF 'acfs_install_pinned_gum_deb' <<<"$body" || fail "cli.modern doesn't install the pinned gum"
}

# mac-flywheel local (#68): cli.modern's cargo tools and update's tealdeer are pinned to one exact release each
# (security.sh ACFS_CARGO_CRATE_PINNED_VERSIONS; 2026-11-16: what acfs-local and the last e2e built, tealdeer from
# crates.io). An unversioned `cargo install <crate>` builds the newest crate, and dropping --locked takes the newest deps.
_mf_cargo_crate_pin() {
    sed -n "/^declare -gA ACFS_CARGO_CRATE_PINNED_VERSIONS=(/,/^)/s/^ *\\[$1\\]=\"\\(.*\\)\"\$/\\1/p" \
        "$PROJECT_ROOT/scripts/lib/security.sh"
}

@test "mac-flywheel: cli.modern's cargo crates and tealdeer are pinned to one exact release each" {
    run _mf_cargo_crate_pin du-dust;  assert_output "1.2.7"
    run _mf_cargo_crate_pin lsd;      assert_output "1.2.0"
    run _mf_cargo_crate_pin bat;      assert_output "0.26.1"
    run _mf_cargo_crate_pin fd-find;  assert_output "10.5.2"
    run _mf_cargo_crate_pin ripgrep;  assert_output "15.2.0"
    run _mf_cargo_crate_pin tealdeer; assert_output "1.9.1"
}

@test "mac-flywheel: _acfs_pinned_cargo_crate_version refuses unpinned crates, prereleases and partial versions" {
    log_error() { echo "log_error $*" >&2; }
    eval "$(sed -n '/^_acfs_pinned_cargo_crate_version() {$/,/^}/p' "$PROJECT_ROOT/install.sh")"
    declare -F _acfs_pinned_cargo_crate_version >/dev/null || fail "_acfs_pinned_cargo_crate_version not found in install.sh"
    local bad
    for bad in "latest" "1.3.0-beta.1" "1.2" "v1.2.0" "*" ""; do
        declare -gA ACFS_CARGO_CRATE_PINNED_VERSIONS=([lsd]="$bad")
        run _acfs_pinned_cargo_crate_version lsd
        assert_failure
        assert_output --partial "Refusing lsd version"
    done
    declare -gA ACFS_CARGO_CRATE_PINNED_VERSIONS=([lsd]="1.2.0")
    run _acfs_pinned_cargo_crate_version bat
    assert_failure
    assert_output --partial "Refusing bat version '<unset>'"
    run _acfs_pinned_cargo_crate_version lsd
    assert_success
    assert_output "1.2.0"
}

@test "mac-flywheel: cli.modern installs each cargo crate at its pin with --locked, never the newest" {
    local body
    body="$(sed -n '/^    _cargo_install() {$/,/^    # Atuin (install as target user)$/p' "$PROJECT_ROOT/install.sh")"
    [[ -n "$body" ]] || fail "cli.modern cargo block not found in install.sh"
    grep -qF '"$cargo_bin" install "$tool" --version "$version" --locked' <<<"$body" || fail "_cargo_install is not pinned"
    grep -qF '"$cargo_bin" install "${cargo_specs[@]}" --locked' <<<"$body" || fail "the batch install is not pinned"
    grep -qF 'cargo_specs+=("$tool@$version")' <<<"$body" || fail "the batch does not name crate@version"
    ! grep -qF 'no --locked' <<<"$body" || fail "an unlocked retry is still there"
    ! grep -qE 'install "\$\{cargo_tools_needed\[@\]\}"' <<<"$body" || fail "an unversioned batch is still there"
}

@test "mac-flywheel: nvm's installer is pinned at v0.41.0, not the vulnerable v0.40.1" {
    local url sha
    url="$(awk '$0=="  nvm:"{getline; print}' "$PROJECT_ROOT/checksums.yaml")"
    sha="$(awk '$0=="  nvm:"{getline; getline; print}' "$PROJECT_ROOT/checksums.yaml")"
    [[ "$url" == *"/nvm-sh/nvm/4e8758a801eea9479b32a904f31093e410ddaba4/install.sh"* ]] || fail "nvm installer not at v0.41.0 (4e8758a8): $url"
    [[ "$sha" == *"045932fe05f0d4247c946f2ec0ec4026dbfd8ce88a5f67ea28d8ea833227f48b"* ]] || fail "nvm installer hash isn't v0.41.0's: $sha"
}

@test "mac-flywheel: install and update both apply argument pins" {
    run grep -F 'acfs_installer_args_with_pins "$tool" "$@"' "$PROJECT_ROOT/install.sh"
    assert_success
    local fn
    fn="$(sed -n '/^update_run_verified_installer_with_env() {$/,/^}/p' "$PROJECT_ROOT/scripts/lib/update.sh")"
    [[ "$fn" == *'acfs_installer_args_with_pins "$tool" "$@"'* ]] || fail "update doesn't apply argument pins"
    [[ "${fn%%acfs_installer_args_with_pins*}" == *update_require_security* ]] || fail "update applies pins before security.sh is loaded"
}

@test "run_as_target_runner strips loader controls before its first external command" {
    local helpers="$PROJECT_ROOT/scripts/lib/install_helpers.sh"

    run /bin/bash --noprofile --norc -c '
        set -euo pipefail
        source "$1"
        [[ "$(/usr/bin/uname -s)" == "Linux" ]] || exit 0

        target_user="$(/usr/bin/id -un)"
        target_home="$(_acfs_resolve_target_home "$target_user")"
        export TARGET_USER="$target_user" TARGET_HOME="$target_home"

        export LD_TRACE_LOADED_OBJECTS=1
        if ! output="$(
            printf '\''%s\n'\'' '\''printf "%s|%s|%s\\n" runner-ok "$TARGET_USER" "$TARGET_HOME"'\'' |
                run_as_target_runner bash -s -- 2>&1
        )"; then
            unset LD_TRACE_LOADED_OBJECTS
            printf "%s\n" "$output" >&2
            exit 1
        fi
        unset LD_TRACE_LOADED_OBJECTS

        [[ "$output" == "runner-ok|$target_user|$target_home" ]]
    ' _ "$helpers"

    assert_success
}

_mf_fake_ubs_origin() {
    # A local stand-in for the UBS fork: one commit whose install.sh reports its
    # arguments and whether stdin is closed, as the real installer is run.
    local origin="$1"
    git init -q "$origin"
    cat > "$origin/install.sh" <<'EOF'
#!/usr/bin/env bash
if read -r -t 1 _line; then stdin=open; else stdin=closed; fi
printf 'fake-ubs-installer args=%s stdin=%s\n' "$*" "$stdin"
EOF
    git -C "$origin" add install.sh
    git -C "$origin" -c user.name=t -c user.email=t@example.invalid commit -q -m fake
    git -C "$origin" rev-parse HEAD
}

_mf_load_ubs_checkout_function() {
    eval "$(sed -n '/^acfs_install_ubs_from_pinned_checkout() {$/,/^}/p' "$PROJECT_ROOT/install.sh")"
    declare -F acfs_install_ubs_from_pinned_checkout >/dev/null \
        || fail "acfs_install_ubs_from_pinned_checkout not found in install.sh"
}

@test "mac-flywheel: UBS pinned-checkout install passes the clean target runner" {
    local current_user
    current_user="$(command id -un)"
    export TARGET_USER="$current_user"
    export TARGET_HOME="$(_acfs_resolve_target_home "$current_user")"
    _mf_load_ubs_checkout_function

    ACFS_UBS_SOURCE_REPO="$BATS_TEST_TMPDIR/ubs-origin"
    ACFS_UBS_SOURCE_SHA="$(_mf_fake_ubs_origin "$ACFS_UBS_SOURCE_REPO")"

    run acfs_install_ubs_from_pinned_checkout --easy-mode --skip-hooks
    assert_success
    assert_output --partial "fake-ubs-installer args=--easy-mode --skip-hooks stdin=closed"
    refute_output --partial "Clean target runner"
}

@test "mac-flywheel: UBS pinned-checkout install refuses a commit that is not the pin" {
    local current_user
    current_user="$(command id -un)"
    export TARGET_USER="$current_user"
    export TARGET_HOME="$(_acfs_resolve_target_home "$current_user")"
    _mf_load_ubs_checkout_function

    ACFS_UBS_SOURCE_REPO="$BATS_TEST_TMPDIR/ubs-origin"
    _mf_fake_ubs_origin "$ACFS_UBS_SOURCE_REPO" >/dev/null
    ACFS_UBS_SOURCE_SHA="0123456789abcdef0123456789abcdef01234567"

    run acfs_install_ubs_from_pinned_checkout --easy-mode --skip-hooks
    assert_failure
    refute_output --partial "fake-ubs-installer"
}

@test "run_as_target_runner preserves verified runner failure status" {
    local current_user
    local current_home
    local status

    current_user="$(command id -un)"
    current_home="$(_acfs_resolve_target_home "$current_user")"
    export TARGET_USER="$current_user"
    export TARGET_HOME="$current_home"

    if printf 'exit 23\n' | run_as_target_runner bash -s --; then
        fail "expected verified runner failure"
    else
        status=$?
    fi

    [[ "$status" -eq 23 ]]
}

@test "run_as_target_runner rejects explicit hook injection and interpreter options" {
    local current_user
    local current_home
    local verified_script="$BATS_TEST_TMPDIR/verified-installer.sh"

    current_user="$(command id -un)"
    current_home="$(_acfs_resolve_target_home "$current_user")"
    export TARGET_USER="$current_user"
    export TARGET_HOME="$current_home"
    printf 'printf ok\\n\n' > "$verified_script"

    run run_as_target_runner env BASH_ENV="$BATS_TEST_TMPDIR/attacker" bash "$verified_script"
    assert_failure
    assert_output --partial "Refusing unapproved clean runner environment variable: BASH_ENV"

    run run_as_target_runner bash -c 'printf pwned'
    assert_failure
    assert_output --partial "requires a regular, non-symlink absolute script file"

    run run_as_target_runner python "$verified_script"
    assert_failure
    assert_output --partial "Refusing unapproved clean target runner: python"
}

@test "installer target-user runners use noninteractive sudo" {
    local helpers="$PROJECT_ROOT/scripts/lib/install_helpers.sh"
    local installer="$PROJECT_ROOT/install.sh"

    run grep -F '"$sudo_bin" -n -u "$user" "$env_bin" "${env_args[@]}" "$sh_bin"' "$helpers"
    assert_success

    run grep -F '"$sudo_bin" -n -u "$user" "$env_bin" "${env_args[@]}" "$sh_bin"' "$installer"
    assert_success

    run grep -F 'postgres_runner=("$postgres_sudo_bin" -n -u postgres -H)' "$installer"
    assert_success
}

@test "installer upgrade setup requires root instead of prompting for sudo" {
    local installer="$PROJECT_ROOT/install.sh"
    local phase

    # Since bf205c78 the upgrade phase refuses non-root up front, so it can
    # never block on a sudo password prompt; it may only advise sudo in logs.
    phase="$(awk '/^run_ubuntu_upgrade_phase\(\) \{/{f=1} f{print} f&&/^\}/{exit}' "$installer")"
    [[ -n "$phase" ]]
    grep -qF 'if [[ $EUID -ne 0 ]]; then' <<<"$phase"
    grep -qF 'Ubuntu auto-upgrade requires running the installer as root' <<<"$phase"

    run grep -nE '(sudo|\$SUDO)' <<<"$(grep -vE '^[[:space:]]*(#|log_)' <<<"$phase")"
    assert_failure
    assert_output ""
}

@test "run_as_target: passwd home overrides stale TARGET_HOME and home-scoped bin dir" {
    local target_home
    local stale_home
    local captured

    target_home="$(create_temp_dir)"
    stale_home="$(create_temp_dir)"
    mkdir -p "$target_home/.local/bin" "$target_home/.acfs" "$stale_home/.local/bin" "$stale_home/.acfs"

    export TARGET_USER="acfstestuser"
    export TARGET_HOME="$stale_home"
    export ACFS_BIN_DIR="$stale_home/.local/bin"
    export ACFS_HOME="$stale_home/.acfs"

    _acfs_getent_passwd_entry() {
        if [[ "${1:-}" == "acfstestuser" ]]; then
            printf 'acfstestuser:x:1000:1000::%s:/bin/bash\n' "$target_home"
            return 0
        fi
        return 1
    }

    use_spy_sudo

    run run_as_target env
    assert_success

    captured="$(cat "$STUB_DIR/sudo.log")"
    [[ "$captured" == *"HOME=$target_home"* ]] || fail "Expected passwd target HOME, got: $captured"
    [[ "$captured" == *"TARGET_HOME=$target_home"* ]] || fail "Expected passwd TARGET_HOME, got: $captured"
    [[ "$captured" == *"ACFS_BIN_DIR=$target_home/.local/bin"* ]] || fail "Expected repaired ACFS_BIN_DIR, got: $captured"
    [[ "$captured" == *"ACFS_HOME=$target_home/.acfs"* ]] || fail "Expected repaired ACFS_HOME, got: $captured"
    [[ "$captured" != *"$stale_home"* ]] || fail "Stale home leaked into target environment: $captured"
}

@test "run_as_target: slash TARGET_HOME is not used as a stale-home rewrite prefix" {
    local target_home
    local captured

    target_home="$(create_temp_dir)"
    mkdir -p "$target_home/.local/bin" "$target_home/.acfs"

    export TARGET_USER="acfstestuser"
    export TARGET_HOME="/"
    export ACFS_BIN_DIR="/usr/local/bin"
    export ACFS_HOME="/opt/acfs"

    _acfs_getent_passwd_entry() {
        if [[ "${1:-}" == "acfstestuser" ]]; then
            printf 'acfstestuser:x:1000:1000::%s:/bin/bash\n' "$target_home"
            return 0
        fi
        return 1
    }

    use_spy_sudo

    run run_as_target env
    assert_success

    captured="$(cat "$STUB_DIR/sudo.log")"
    [[ "$captured" == *"HOME=$target_home"* ]] || fail "Expected passwd target HOME, got: $captured"
    [[ "$captured" == *"TARGET_HOME=$target_home"* ]] || fail "Expected passwd TARGET_HOME, got: $captured"
    [[ "$captured" == *"ACFS_BIN_DIR=/usr/local/bin"* ]] || fail "Slash TARGET_HOME rewrote ACFS_BIN_DIR: $captured"
    [[ "$captured" == *"ACFS_HOME=/opt/acfs"* ]] || fail "Slash TARGET_HOME rewrote ACFS_HOME: $captured"
}

@test "primary bin helpers fail clearly without HOME or ACFS_BIN_DIR" {
    run env -i PATH="/usr/bin:/bin" bash -c 'set -euo pipefail; source "$1"; source "$2"; acfs_link_primary_bin_command /tmp/source cmd' _ "$PROJECT_ROOT/scripts/lib/logging.sh" "$PROJECT_ROOT/scripts/lib/install_helpers.sh"
    assert_failure
    assert_output --partial "ACFS_BIN_DIR must be an absolute path"
    refute_output --partial "unbound variable"

    run env -i PATH="/usr/bin:/bin" bash -c 'set -euo pipefail; source "$1"; source "$2"; acfs_install_executable_into_primary_bin /tmp/source cmd' _ "$PROJECT_ROOT/scripts/lib/logging.sh" "$PROJECT_ROOT/scripts/lib/install_helpers.sh"
    assert_failure
    assert_output --partial "ACFS_BIN_DIR must be an absolute path"
    refute_output --partial "unbound variable"
}

@test "run_as_target: preserves ACFS bootstrap context for generated child shells" {
    export TARGET_USER="testuser"
    export TARGET_HOME="/home/testuser"
    export ACFS_HOME="/home/testuser/.acfs"
    export ACFS_BIN_DIR="/home/testuser/.local/bin"
    export ACFS_BOOTSTRAP_DIR="/tmp/acfs-bootstrap"
    export ACFS_LIB_DIR="/tmp/acfs-bootstrap/scripts/lib"
    export ACFS_GENERATED_DIR="/tmp/acfs-bootstrap/scripts/generated"
    export ACFS_ASSETS_DIR="/tmp/acfs-bootstrap/acfs"
    export ACFS_CHECKSUMS_YAML="/tmp/acfs-bootstrap/checksums.yaml"
    export ACFS_MANIFEST_YAML="/tmp/acfs-bootstrap/acfs.manifest.yaml"
    export CHECKSUMS_FILE="/tmp/acfs-bootstrap/checksums.yaml"
    export ACFS_REF="main"

    _acfs_getent_passwd_entry() {
        if [[ "${1:-}" == "testuser" ]]; then
            printf 'testuser:x:1000:1000::/home/testuser:/bin/bash\n'
            return 0
        fi
        return 1
    }

    use_spy_sudo

    run run_as_target env
    assert_success

    local captured
    captured="$(cat "$STUB_DIR/sudo.log")"
    [[ "$captured" == *"ACFS_BOOTSTRAP_DIR=/tmp/acfs-bootstrap"* ]] || fail "Missing ACFS_BOOTSTRAP_DIR: $captured"
    [[ "$captured" == *"ACFS_LIB_DIR=/tmp/acfs-bootstrap/scripts/lib"* ]] || fail "Missing ACFS_LIB_DIR: $captured"
    [[ "$captured" == *"ACFS_GENERATED_DIR=/tmp/acfs-bootstrap/scripts/generated"* ]] || fail "Missing ACFS_GENERATED_DIR: $captured"
    [[ "$captured" == *"ACFS_ASSETS_DIR=/tmp/acfs-bootstrap/acfs"* ]] || fail "Missing ACFS_ASSETS_DIR: $captured"
    [[ "$captured" == *"ACFS_CHECKSUMS_YAML=/tmp/acfs-bootstrap/checksums.yaml"* ]] || fail "Missing ACFS_CHECKSUMS_YAML: $captured"
    [[ "$captured" == *"ACFS_MANIFEST_YAML=/tmp/acfs-bootstrap/acfs.manifest.yaml"* ]] || fail "Missing ACFS_MANIFEST_YAML: $captured"
    [[ "$captured" == *"CHECKSUMS_FILE=/tmp/acfs-bootstrap/checksums.yaml"* ]] || fail "Missing CHECKSUMS_FILE: $captured"
    [[ "$captured" == *"ACFS_REF=main"* ]] || fail "Missing ACFS_REF: $captured"
}

@test "_acfs_resolve_target_home: fails closed when NSS cannot resolve another user" {
    stub_command "getent" "" 2
    export HOME="$BATS_TEST_TMPDIR/current-home"

    run _acfs_resolve_target_home "missinguser"
    assert_failure
    assert_output ""
}

# mac-flywheel local fix (fork issue #1): the current-user HOME fallback is
# only reachable for a non-root user (root resolves to /root before it), so
# these tests pin a non-root current user instead of inheriting the runner's.
use_fixture_current_user() {
    ACFS_FIXTURE_CURRENT_USER="acfsfixtureuser"
    _acfs_resolve_current_user() {
        printf '%s\n' "$ACFS_FIXTURE_CURRENT_USER"
    }
}

@test "_acfs_resolve_target_home: ignores slash passwd homes and falls back to current HOME" {
    local current_user
    use_fixture_current_user
    current_user="$ACFS_FIXTURE_CURRENT_USER"
    export HOME="$BATS_TEST_TMPDIR/current-home"
    mkdir -p "$HOME"

    _acfs_getent_passwd_entry() {
        if [[ "${1:-}" == "$current_user" ]]; then
            printf '%s\n' "$current_user:x:1000:1000::/:/bin/bash"
            return 0
        fi
        return 2
    }

    run _acfs_resolve_target_home "$current_user"
    assert_success
    assert_output "$HOME"
}

@test "_acfs_resolve_target_home: current HOME fallback cannot override explicit target home" {
    local current_user
    local current_home
    local target_home

    use_fixture_current_user
    current_user="$ACFS_FIXTURE_CURRENT_USER"
    current_home="$(create_temp_dir)"
    target_home="$(create_temp_dir)"
    export HOME="$current_home"

    _acfs_getent_passwd_entry() {
        return 2
    }

    run _acfs_resolve_target_home "$current_user" "$target_home"
    assert_failure
    assert_output ""

    run _acfs_resolve_target_home "$current_user" "$current_home"
    assert_success
    assert_output "$current_home"
}

@test "_acfs_resolve_target_home: rejects slash HOME for current user when passwd resolution is unavailable" {
    local current_user
    use_fixture_current_user
    current_user="$ACFS_FIXTURE_CURRENT_USER"
    export HOME="/"

    _acfs_getent_passwd_entry() {
        return 2
    }

    run _acfs_resolve_target_home "$current_user"
    assert_failure
    assert_output ""
}

@test "run_as_target: fails closed when target home cannot be resolved" {
    export TARGET_USER="missinguser"
    unset TARGET_HOME ACFS_BIN_DIR ACFS_HOME
    stub_command "getent" "" 2
    use_spy_sudo

    run run_as_target env
    assert_failure
    assert_output --partial "Invalid TARGET_HOME for 'missinguser': <empty>"

    if [[ -f "$STUB_DIR/sudo.log" ]] && [[ -s "$STUB_DIR/sudo.log" ]]; then
        fail "run_as_target should not invoke sudo when TARGET_HOME cannot be resolved"
    fi
}

@test "run_as_target: rejects slash TARGET_HOME override" {
    export TARGET_USER="testuser"
    export TARGET_HOME="/"
    use_spy_sudo

    run run_as_target env
    assert_failure
    assert_output --partial "Invalid TARGET_HOME for 'testuser': /"

    if [[ -f "$STUB_DIR/sudo.log" ]] && [[ -s "$STUB_DIR/sudo.log" ]]; then
        fail "run_as_target should not invoke sudo when TARGET_HOME is '/'"
    fi
}

@test "run_as_target: rejects invalid TARGET_USER before sudo" {
    export TARGET_USER="../bad user"
    export TARGET_HOME="/home/testuser"
    use_spy_sudo

    run run_as_target env
    assert_failure
    assert_output --partial "Invalid TARGET_USER '../bad user'"

    if [[ -f "$STUB_DIR/sudo.log" ]] && [[ -s "$STUB_DIR/sudo.log" ]]; then
        fail "run_as_target should not invoke sudo for invalid TARGET_USER"
    fi
}

@test "_acfs_resolve_target_home: ignores function-poisoned passwd and identity shims" {
    local current_user=""
    local current_home=""

    current_user="$(command id -un 2>/dev/null || command whoami 2>/dev/null)"
    [[ -n "$current_user" ]] || skip "Could not resolve current user"
    [[ "$current_user" != "root" ]] || skip "Test requires a non-root current user"

    current_home="$(command getent passwd "$current_user" | cut -d: -f6)"
    [[ -n "$current_home" ]] || skip "Could not resolve current home from passwd"
    export HOME="$current_home"

    getent() {
        printf '%s\n' 'poisoned:x:0:0::/tmp/poisoned:/bin/bash'
    }
    id() {
        printf '%s\n' 'poisoned'
    }
    whoami() {
        printf '%s\n' 'poisoned'
    }

    run _acfs_resolve_target_home "$current_user"
    assert_success
    assert_output "$current_home"
}

@test "run_as_target: ignores function-poisoned whoami on same-user fast path" {
    local current_user=""
    local current_home=""

    current_user="$(command id -un 2>/dev/null || command whoami 2>/dev/null)"
    [[ -n "$current_user" ]] || skip "Could not resolve current user"
    [[ "$current_user" != "root" ]] || skip "Test requires a non-root current user"

    current_home="$(command getent passwd "$current_user" | cut -d: -f6)"
    [[ -n "$current_home" ]] || skip "Could not resolve current home from passwd"

    export TARGET_USER="$current_user"
    export TARGET_HOME="$current_home"
    unset ACFS_BIN_DIR ACFS_HOME

    whoami() {
        printf '%s\n' 'poisoned'
    }

    use_spy_sudo

    run run_as_target env
    assert_success
    assert_output --partial "HOME=$current_home"

    if [[ -f "$STUB_DIR/sudo.log" ]] && [[ -s "$STUB_DIR/sudo.log" ]]; then
        fail "run_as_target should not invoke sudo on the same-user fast path"
    fi
}

@test "run_as_target: same-user fast path preserves caller directory" {
    local caller_dir="$BATS_TEST_TMPDIR/caller"
    local target_home="$BATS_TEST_TMPDIR/target home"
    local after_pwd=""
    local status=0

    mkdir -p "$caller_dir" "$target_home"

    export TARGET_USER="testuser"
    export TARGET_HOME="$target_home"
    unset ACFS_BIN_DIR ACFS_HOME

    _acfs_resolve_current_user() {
        printf 'testuser\n'
    }

    _acfs_getent_passwd_entry() {
        if [[ "${1:-}" == "testuser" ]]; then
            printf 'testuser:x:1000:1000::%s:/bin/bash\n' "$target_home"
            return 0
        fi
        return 1
    }

    cd "$caller_dir" || fail "failed to enter caller dir"
    run_as_target true || status=$?
    after_pwd="$(pwd -P)"
    cd "$PROJECT_ROOT" || true

    [[ "$status" -eq 0 ]] || fail "run_as_target failed with status $status"
    [[ "$after_pwd" == "$caller_dir" ]] || fail "run_as_target leaked cwd: $after_pwd"
}

@test "acfs_ensure_primary_bin_dir: rejects invalid ACFS_BIN_DIR before mkdir" {
    export TARGET_USER="testuser"
    export TARGET_HOME="/home/testuser"
    export ACFS_BIN_DIR="relative/bin"
    use_spy_sudo

    run_as_target() {
        echo "run_as_target invoked"
        return 0
    }

    run acfs_ensure_primary_bin_dir
    assert_failure
    assert_output --partial "ACFS_BIN_DIR must be an absolute path and cannot be '/'"
    refute_output --partial "run_as_target invoked"

    if [[ -f "$STUB_DIR/sudo.log" ]] && [[ -s "$STUB_DIR/sudo.log" ]]; then
        fail "acfs_ensure_primary_bin_dir should not invoke sudo for invalid ACFS_BIN_DIR"
    fi
}

@test "acfs_ensure_primary_bin_dir: does not use current HOME when TARGET_HOME is unresolved" {
    export TARGET_USER="missinguser"
    unset TARGET_HOME
    export HOME="$(create_temp_dir)"
    export ACFS_BIN_DIR="/usr/local/bin"

    use_spy_sudo
    stub_command "getent" "" 2
    stub_command "id" "otheruser" 0
    stub_command "whoami" "otheruser" 0

    run acfs_ensure_primary_bin_dir
    assert_failure
    assert_output --partial "Invalid TARGET_HOME for 'missinguser'"

    if [[ -f "$STUB_DIR/sudo.log" ]] && [[ -s "$STUB_DIR/sudo.log" ]]; then
        fail "acfs_ensure_primary_bin_dir should not invoke sudo when TARGET_HOME cannot be resolved"
    fi
}

@test "_acfs_run_root_bin_command: rejects bare command names" {
    run _acfs_run_root_bin_command mkdir -p "$BATS_TEST_TMPDIR/root-bin"

    assert_failure
    assert_output --partial "Root primary bin command must be an absolute trusted path"
}

@test "primary bin helpers resolve trusted coreutils before root-owned writes" {
    local calls_file="$BATS_TEST_TMPDIR/primary-bin-root-calls.log"

    export TARGET_USER="testuser"
    export TARGET_HOME="/home/testuser"
    export ACFS_BIN_DIR="/usr/local/bin"

    _acfs_system_binary_path() {
        case "${1:-}" in
            mkdir|ln|install)
                printf '/trusted/%s\n' "$1"
                return 0
                ;;
        esac
        return 1
    }

    _acfs_run_root_bin_command() {
        printf '%s\n' "$*" >> "$calls_file"
        return 0
    }

    run acfs_link_primary_bin_command /tmp/source-tool tool
    assert_success

    run acfs_install_executable_into_primary_bin /tmp/source-tool installed-tool
    assert_success

    local calls
    calls="$(cat "$calls_file")"
    [[ "$calls" == *"/trusted/mkdir -p /usr/local/bin"* ]] || fail "mkdir was not trusted: $calls"
    [[ "$calls" == *"/trusted/ln -sf /tmp/source-tool /usr/local/bin/tool"* ]] || fail "ln was not trusted: $calls"
    [[ "$calls" == *"/trusted/install -m 0755 /tmp/source-tool /usr/local/bin/installed-tool"* ]] || fail "install was not trusted: $calls"
    [[ "$calls" != *$'\n'"mkdir "* ]] || fail "bare mkdir leaked into root helper: $calls"
    [[ "$calls" != *$'\n'"ln "* ]] || fail "bare ln leaked into root helper: $calls"
    [[ "$calls" != *$'\n'"install "* ]] || fail "bare install leaked into root helper: $calls"
}

@test "_acfs_force_reinstall_enabled: returns 0 when true" {
    export ACFS_FORCE_REINSTALL="true"
    run _acfs_force_reinstall_enabled
    assert_success
}

@test "_acfs_force_reinstall_enabled: returns 1 when false" {
    export ACFS_FORCE_REINSTALL="false"
    run _acfs_force_reinstall_enabled
    assert_failure
}

# -------------------------------------------------
# Skip-if-installed tests (bd-1eop)
# -------------------------------------------------

@test "acfs_module_is_installed: returns false when no check defined" {
    # Clear installed_check arrays
    unset ACFS_MODULE_INSTALLED_CHECK ACFS_MODULE_INSTALLED_CHECK_RUN_AS
    declare -gA ACFS_MODULE_INSTALLED_CHECK=()
    declare -gA ACFS_MODULE_INSTALLED_CHECK_RUN_AS=()

    run acfs_module_is_installed "mod1"
    assert_failure
}

@test "acfs_module_is_installed: returns true when check succeeds" {
    unset ACFS_MODULE_INSTALLED_CHECK ACFS_MODULE_INSTALLED_CHECK_RUN_AS
    declare -gA ACFS_MODULE_INSTALLED_CHECK=( ["mod1"]="true" )
    declare -gA ACFS_MODULE_INSTALLED_CHECK_RUN_AS=( ["mod1"]="current" )

    run acfs_module_is_installed "mod1"
    assert_success
}

@test "acfs_module_is_installed: returns false when check fails" {
    unset ACFS_MODULE_INSTALLED_CHECK ACFS_MODULE_INSTALLED_CHECK_RUN_AS
    declare -gA ACFS_MODULE_INSTALLED_CHECK=( ["mod1"]="false" )
    declare -gA ACFS_MODULE_INSTALLED_CHECK_RUN_AS=( ["mod1"]="current" )

    run acfs_module_is_installed "mod1"
    assert_failure
}

@test "acfs_should_skip_module: skips installed modules" {
    unset ACFS_MODULE_INSTALLED_CHECK ACFS_MODULE_INSTALLED_CHECK_RUN_AS
    declare -gA ACFS_MODULE_INSTALLED_CHECK=( ["mod1"]="true" )
    declare -gA ACFS_MODULE_INSTALLED_CHECK_RUN_AS=( ["mod1"]="current" )
    declare -gA ACFS_MODULE_VERIFY_COUNT=( ["mod1"]="1" )
    declare -gA ACFS_MODULE_VERIFY_COMMAND=( ["mod1.0"]="true" )
    declare -gA ACFS_MODULE_VERIFY_RUN_AS=( ["mod1"]="current" )
    export ACFS_FORCE_REINSTALL=false

    run acfs_should_skip_module "mod1"
    assert_success  # 0 means should skip
}

@test "acfs_should_skip_module: does not skip when force reinstall" {
    unset ACFS_MODULE_INSTALLED_CHECK ACFS_MODULE_INSTALLED_CHECK_RUN_AS
    declare -gA ACFS_MODULE_INSTALLED_CHECK=( ["mod1"]="true" )
    declare -gA ACFS_MODULE_INSTALLED_CHECK_RUN_AS=( ["mod1"]="current" )
    export ACFS_FORCE_REINSTALL=true

    run acfs_should_skip_module "mod1"
    assert_failure  # 1 means do not skip (install)
}

@test "acfs_should_skip_module: requires live verification even when presence check passes" {
    declare -gA ACFS_MODULE_INSTALLED_CHECK=( ["mod1"]="true" )
    declare -gA ACFS_MODULE_INSTALLED_CHECK_RUN_AS=( ["mod1"]="current" )
    declare -gA ACFS_MODULE_VERIFY_COUNT=( ["mod1"]="1" )
    declare -gA ACFS_MODULE_VERIFY_COMMAND=( ["mod1.0"]="false" )
    declare -gA ACFS_MODULE_VERIFY_RUN_AS=( ["mod1"]="current" )
    ACFS_FORCE_REINSTALL=false

    run acfs_should_skip_module mod1
    assert_failure

    ACFS_MODULE_VERIFY_COMMAND[mod1.0]="true"
    run acfs_should_skip_module mod1
    assert_success

    unset ACFS_MODULE_VERIFY_COUNT
    run acfs_should_skip_module mod1
    assert_failure
}

@test "acfs_run_verification_shell: mode survives cleared transports and is exported to children" {
    # These are transport boundaries, not evidence of a privilege transition.
    # The actual guardian and native check still run with GNU timeout.
    run_as_root_shell() {
        printf 'context:root\n'
        /usr/bin/env -i PATH=/usr/bin:/bin /bin/bash --noprofile --norc -p -c "$1"
    }
    run_as_target_shell() {
        printf 'context:target_user\n'
        /usr/bin/env -i PATH=/usr/bin:/bin /bin/bash --noprofile --norc -p -c "$1"
    }
    run_as_current_shell() {
        printf 'context:current\n'
        /usr/bin/env -i PATH=/usr/bin:/bin /bin/bash --noprofile --norc -p -c "$1"
    }

    local mode context expected
    local check_cmd='printf "shell:%s\n" "$MODE"; /bin/bash -p -c '\''printf "child:%s\n" "$MODE"'\'''
    for mode in safe vibe; do
        MODE="$mode"
        export -n MODE
        for context in root target_user current; do
            run acfs_run_verification_shell "$context" "$check_cmd"
            assert_success
            printf -v expected 'context:%s\nshell:%s\nchild:%s' "$context" "$mode" "$mode"
            assert_output "$expected"
        done
    done
}

@test "acfs_run_verification_shell: authored user check honors safe and preserves vibe failures" {
    source "$PROJECT_ROOT/scripts/generated/manifest_index.sh"
    # Define the account boundary inside the authored shell; never exercise
    # the host account or sudoers, while using the shipped mode predicate.
    local check_cmd='runuser() { printf "passwordless check\n"; return 41; }; '
    check_cmd+="${ACFS_MODULE_VERIFY_COMMAND[users.ubuntu.1]}"
    run_as_root_shell() {
        /usr/bin/env -i PATH=/usr/bin:/bin /bin/bash --noprofile --norc -p -c "$1"
    }

    MODE=safe
    export -n MODE
    run acfs_run_verification_shell root "$check_cmd"
    assert_success
    assert_output ""

    MODE=vibe
    run acfs_run_verification_shell root "$check_cmd"
    assert_equal "$status" 41
    assert_output "passwordless check"
}

@test "acfs_run_verification_shell: invalid mode fails before entering any transport" {
    local marker="$BATS_TEST_TMPDIR/invalid-mode-transport"
    run_as_root_shell() { touch "$marker"; }
    run_as_target_shell() { touch "$marker"; }
    run_as_current_shell() { touch "$marker"; }
    MODE=unsupported
    export -n MODE
    local context
    for context in root target_user current; do
        run acfs_run_verification_shell "$context" true
        assert_failure
        [[ ! -e "$marker" ]] || fail "Invalid mode reached $context transport"
    done
}

# Use the real timeout and strict-shell runners. The fixture scales only the
# declared 120-second production allowance to keep a regression test short;
# its TERM-resistant child still exercises timeout's real kill escalation.
# mac-flywheel local fix (Dicklesworthstone/agentic_coding_flywheel_setup#507):
# a non-root caller reaches the root verification context through
# `sudo -n env <allow-list>`, which drops ACFS_VERIFY_FIXTURE_ROOT, so scripts
# that run there must carry the fixture path themselves. Writes stdin to $1
# with ACFS_VERIFY_FIXTURE_ROOT assigned right after the shebang line.
_write_verification_fixture_script() {
    local path="$1" shebang=""
    IFS= read -r shebang
    {
        printf '%s\n' "$shebang"
        printf 'ACFS_VERIFY_FIXTURE_ROOT=%q\n' "$ACFS_VERIFY_FIXTURE_ROOT"
        cat
    } > "$path"
}

setup_verification_deadline_fixture() {
    export ACFS_VERIFY_FIXTURE_ROOT="$BATS_TEST_TMPDIR/verification"
    export ACFS_VERIFY_FIXTURE_SOURCE="$PROJECT_ROOT"
    mkdir -p "$ACFS_VERIFY_FIXTURE_ROOT"
    _write_verification_fixture_script "$ACFS_VERIFY_FIXTURE_ROOT/timeout" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$1 $2" >> "$ACFS_VERIFY_FIXTURE_ROOT/timeouts"
[[ "$1" == --kill-after=2s && "$2" == 120s ]] || exit 98
shift 2
printf '%s\n' "$BASHPID" > "$ACFS_VERIFY_FIXTURE_ROOT/timeout-pid"
duration=0.3s
[[ "${ACFS_VERIFY_FIXTURE_INTERRUPT:-false}" != true ]] || duration=7s
exec /usr/bin/timeout --kill-after=0.3s "$duration" "$@"
EOF
    _write_verification_fixture_script "$ACFS_VERIFY_FIXTURE_ROOT/hanging-tool" <<'EOF'
#!/usr/bin/env bash
trap '' TERM
while read -r key value; do
    if [[ "$key" == Pid: ]]; then
        printf '%s\n' "$value" > "$ACFS_VERIFY_FIXTURE_ROOT/probe-pid"
        break
    fi
done < /proc/self/status
(
    while read -r key value; do
        if [[ "$key" == Pid: ]]; then
            printf '%s\n' "$value" > "$ACFS_VERIFY_FIXTURE_ROOT/child-pid"
            break
        fi
    done < /proc/self/status
    printf 'started\n' > "$ACFS_VERIFY_FIXTURE_ROOT/started"
    # A broken implementation must fail the test without leaving an infinite
    # fixture behind. This is far longer than the scaled 0.3s probe deadline.
    fixture_end=$((SECONDS + 6))
    while (( SECONDS < fixture_end )); do /bin/sleep 0.05; done
) &
wait
EOF
    cat > "$ACFS_VERIFY_FIXTURE_ROOT/runner" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
# DSR can export its own log functions without their private array state.
# Initialize the repository's real logging in this standalone strict child.
unset -f log_error log_warn log_detail
unset _ACFS_LOGGING_SH_LOADED
source "$ACFS_VERIFY_FIXTURE_SOURCE/scripts/lib/logging.sh"
source "${ACFS_VERIFY_FIXTURE_HELPERS:-$ACFS_VERIFY_FIXTURE_SOURCE/scripts/lib/install_helpers.sh}"
_acfs_system_binary_path() {
    if [[ "$1" == timeout ]]; then
        [[ "${ACFS_VERIFY_FIXTURE_NO_TIMEOUT:-false}" != true ]] || return 1
        printf '%s/timeout\n' "$ACFS_VERIFY_FIXTURE_ROOT"
        return 0
    fi
    local candidate
    for candidate in "/usr/bin/$1" "/bin/$1" "/usr/sbin/$1" "/sbin/$1"; do
        if [[ -x "$candidate" ]]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    return 1
}
# This is an identity fixture, not evidence of a real privilege transition.
run_as_target() { HOME="$ACFS_VERIFY_FIXTURE_ROOT/target-home" "$@"; }
ACFS_MANIFEST_INDEX_LOADED=true
ACFS_FORCE_REINSTALL=false
declare -A ACFS_MODULE_INSTALLED_CHECK=([fixture]="$2")
declare -A ACFS_MODULE_INSTALLED_CHECK_RUN_AS=([fixture]="${3:-current}")
declare -A ACFS_MODULE_VERIFY_COUNT=([fixture]=2)
declare -A ACFS_MODULE_VERIFY_COMMAND=([fixture.0]="$2" [fixture.1]='touch "$ACFS_VERIFY_FIXTURE_ROOT/later-check"')
declare -A ACFS_MODULE_VERIFY_RUN_AS=([fixture]="${3:-current}")
result=0
case "$1" in
    present) acfs_module_is_installed fixture || result=$? ;;
    verify) acfs_verify_module fixture || result=$? ;;
    skip) acfs_should_skip_module fixture || result=$? ;;
    command) acfs_run_verification_command "${3:-current}" /bin/bash -c 'exit 41' || result=$? ;;
    interrupt)
        ACFS_VERIFY_FIXTURE_INTERRUPT=true acfs_run_verification_shell current "$2" &
        probe_runner_pid=$!
        for (( attempt=0; attempt<200; attempt++ )); do
            [[ ! -s "$ACFS_VERIFY_FIXTURE_ROOT/started" ]] || break
            /bin/sleep 0.01
        done
        [[ -s "$ACFS_VERIFY_FIXTURE_ROOT/started" ]] || exit 99
        # Signal from the same PID namespace as timeout. The /proc PID files
        # below are for read-only liveness assertions by the test harness.
        IFS= read -r timeout_pid < "$ACFS_VERIFY_FIXTURE_ROOT/timeout-pid"
        kill -TERM "$timeout_pid"
        wait "$probe_runner_pid" || result=$?
        ;;
    nvm)
        # mac-flywheel: the Node helpers work on the pinned version (security.sh ACFS_NODE_PINNED_VERSION).
        ACFS_NODE_PINNED_VERSION="$(sed -n 's/^ACFS_NODE_PINNED_VERSION="\(.*\)"$/\1/p' "$ACFS_VERIFY_FIXTURE_SOURCE/scripts/lib/security.sh")"
        for function_name in _acfs_pinned_node_version _target_has_nvm_node _target_pinned_nvm_node_bin _ensure_target_nvm_node; do
            eval "$(sed -n "/^${function_name}() {$/,/^}/p" "$ACFS_VERIFY_FIXTURE_SOURCE/install.sh")"
        done
        TARGET_HOME="$ACFS_VERIFY_FIXTURE_ROOT/target-home"
        TARGET_USER=fixture
        try_step() { shift; "$@"; }
        acfs_run_verified_upstream_script_as_target() {
            [[ "$*" == 'nvm bash' ]] || return 98
            touch "$ACFS_VERIFY_FIXTURE_ROOT/nvm-installer-attempted"
        }
        try_step_optional() {
            touch "$ACFS_VERIFY_FIXTURE_ROOT/node-installer-attempted"
            if [[ "${ACFS_VERIFY_FIXTURE_REPAIR:-false}" == true ]]; then
                printf '#!/bin/sh\nprintf "v%s\\n"\n' "$ACFS_NODE_PINNED_VERSION" > "$TARGET_HOME/.nvm/versions/node/v$ACFS_NODE_PINNED_VERSION/bin/node"
            fi
            # nvm can return 11 after a working Node has been installed.
            return 11
        }
        _ensure_target_nvm_node || result=$?
        ;;
    argv)
        acfs_run_verification_command target_user "$ACFS_VERIFY_FIXTURE_ROOT/quoted tool" \
            'literal; $(touch "$ACFS_VERIFY_FIXTURE_ROOT/injected")' || result=$?
        ;;
    stdin)
        acfs_verify_module fixture || result=$?
        IFS= read -r remaining
        printf 'remaining:%s\n' "$remaining"
        ;;
    phase)
        source "$ACFS_VERIFY_FIXTURE_SOURCE/scripts/lib/state.sh"
        ACFS_HOME="$ACFS_VERIFY_FIXTURE_ROOT/state"
        ACFS_STATE_FILE="$ACFS_HOME/state.json"
        ACFS_MODULE_FAILURES=()
        acfs_verify_phase() { acfs_verify_module fixture; }
        state_init
        run_phase languages 'Language verification' true || result=$?
        state_is_phase_completed languages && exit 99
        ;;
esac
printf 'returned:%s\n' "$result"
exit "$result"
EOF
    chmod +x "$ACFS_VERIFY_FIXTURE_ROOT/timeout" "$ACFS_VERIFY_FIXTURE_ROOT/hanging-tool" "$ACFS_VERIFY_FIXTURE_ROOT/runner"
}

assert_verification_fixture_stopped() {
    local pid_file pid state attempt
    for pid_file in probe-pid child-pid; do
        pid="$(cat "$ACFS_VERIFY_FIXTURE_ROOT/$pid_file")"
        for (( attempt=0; attempt<50; attempt++ )); do
            state="$(awk '{print $3}' "/proc/$pid/stat" 2>/dev/null || true)"
            [[ -n "$state" && "$state" != Z ]] || break
            /bin/sleep 0.01
        done
        if [[ -n "$state" && "$state" != Z ]]; then
            fail "Timed-out probe still running: $pid ($state)"
            return 1
        fi
    done
}

@test "acfs_verify_module: bounds a TERM-resistant check before later checks" {
    setup_verification_deadline_fixture

    run /usr/bin/timeout --kill-after=0.2s 8s "$ACFS_VERIFY_FIXTURE_ROOT/runner" verify \
        '"$ACFS_VERIFY_FIXTURE_ROOT/hanging-tool" & wait'
    [[ -f "$ACFS_VERIFY_FIXTURE_ROOT/started" ]]
    assert_equal "$status" 1
    assert_output --partial 'returned:1'
    [[ ! -e "$ACFS_VERIFY_FIXTURE_ROOT/later-check" ]]
    [[ "$(cat "$ACFS_VERIFY_FIXTURE_ROOT/timeouts")" == '--kill-after=2s 120s' ]]
    assert_verification_fixture_stopped
}

@test "acfs_run_verification_shell: interruption kills a resistant check and its child" {
    setup_verification_deadline_fixture

    run /usr/bin/timeout --kill-after=0.2s 15s "$ACFS_VERIFY_FIXTURE_ROOT/runner" interrupt \
        '"$ACFS_VERIFY_FIXTURE_ROOT/hanging-tool" & wait'
    assert_equal "$status" 137
    assert_output --partial 'returned:137'
    assert_verification_fixture_stopped
}

@test "acfs_module_is_installed: bounds hanging presence checks in every execution context" {
    setup_verification_deadline_fixture
    local context check
    # Absolute and pre-quoted: the root context's shell has no
    # ACFS_VERIFY_FIXTURE_ROOT when the suite runs as a normal user (#507).
    printf -v check 'exec %q' "$ACFS_VERIFY_FIXTURE_ROOT/hanging-tool"
    for context in current root target_user; do
        run /usr/bin/timeout --kill-after=0.2s 8s "$ACFS_VERIFY_FIXTURE_ROOT/runner" present \
            "$check" "$context"
        assert_equal "$status" 137
        assert_output --partial 'returned:137'
        assert_verification_fixture_stopped
    done
    [[ "$(wc -l < "$ACFS_VERIFY_FIXTURE_ROOT/timeouts")" == 3 ]]
}

@test "acfs_verify_module: fails closed when the trusted timeout is unavailable" {
    setup_verification_deadline_fixture
    export ACFS_VERIFY_FIXTURE_NO_TIMEOUT=true

    run "$ACFS_VERIFY_FIXTURE_ROOT/runner" verify \
        'touch "$ACFS_VERIFY_FIXTURE_ROOT/unbounded-check"'
    assert_equal "$status" 1
    assert_output --partial 'returned:1'
    [[ ! -e "$ACFS_VERIFY_FIXTURE_ROOT/unbounded-check" ]]
    [[ ! -e "$ACFS_VERIFY_FIXTURE_ROOT/later-check" ]]
}

@test "acfs_run_verification_command: preserves native failure status in the target context" {
    setup_verification_deadline_fixture

    run "$ACFS_VERIFY_FIXTURE_ROOT/runner" command '' target_user
    assert_equal "$status" 41
    assert_output --partial 'returned:41'
}

@test "acfs_run_verification_command: preserves literal argv and the target environment" {
    setup_verification_deadline_fixture
    cat > "$ACFS_VERIFY_FIXTURE_ROOT/quoted tool" <<'EOF'
#!/usr/bin/env bash
[[ "$HOME" == "$ACFS_VERIFY_FIXTURE_ROOT/target-home" ]] || exit 42
[[ $# -eq 1 ]] || exit 43
printf 'argument:%s\n' "$1"
EOF
    chmod +x "$ACFS_VERIFY_FIXTURE_ROOT/quoted tool"

    run "$ACFS_VERIFY_FIXTURE_ROOT/runner" argv '' target_user
    assert_success
    assert_output --partial 'argument:literal; $(touch "$ACFS_VERIFY_FIXTURE_ROOT/injected")'
    assert_output --partial 'returned:0'
    [[ ! -e "$ACFS_VERIFY_FIXTURE_ROOT/injected" ]]
}

@test "acfs_verify_module: preserves helpers embedded in the authored check" {
    setup_verification_deadline_fixture

    run "$ACFS_VERIFY_FIXTURE_ROOT/runner" verify '
        fixture_manifest_helper() {
            [[ "$HOME" == "$ACFS_VERIFY_FIXTURE_ROOT/target-home" ]] || return 42
            printf "ready\n" > "$ACFS_VERIFY_FIXTURE_ROOT/embedded-helper"
        }
        fixture_manifest_helper
    ' target_user
    assert_success
    [[ "$(cat "$ACFS_VERIFY_FIXTURE_ROOT/embedded-helper")" == ready ]]
    [[ -f "$ACFS_VERIFY_FIXTURE_ROOT/later-check" ]]
}

@test "acfs_verify_module: checks cannot consume the installer's input" {
    setup_verification_deadline_fixture
    printf 'remaining-installer-input\n' > "$ACFS_VERIFY_FIXTURE_ROOT/input"

    run bash -c '"$ACFS_VERIFY_FIXTURE_ROOT/runner" stdin "read -r stolen" < "$ACFS_VERIFY_FIXTURE_ROOT/input"'
    assert_equal "$status" 1
    assert_output --partial 'remaining:remaining-installer-input'
    assert_output --partial 'returned:1'
    [[ ! -e "$ACFS_VERIFY_FIXTURE_ROOT/later-check" ]]
}

@test "run_phase: a timed-out verifier never creates a completed checkpoint" {
    setup_verification_deadline_fixture

    run /usr/bin/timeout --kill-after=0.2s 15s "$ACFS_VERIFY_FIXTURE_ROOT/runner" phase \
        'exec "$ACFS_VERIFY_FIXTURE_ROOT/hanging-tool"'
    assert_equal "$status" 1
    assert_output --partial 'returned:1'
    jq -e '.failed_phase == "languages" and (.completed_phases | index("languages")) == null' \
        "$ACFS_VERIFY_FIXTURE_ROOT/state/state.json"
}

@test "_ensure_target_nvm_node: repairs a hung Node instead of hanging again during recovery" {
    setup_verification_deadline_fixture
    export ACFS_VERIFY_FIXTURE_REPAIR=true
    local node_bin="$ACFS_VERIFY_FIXTURE_ROOT/target-home/.nvm/versions/node/v$(_mf_pinned_node)/bin"
    mkdir -p "$node_bin"
    cp "$ACFS_VERIFY_FIXTURE_ROOT/hanging-tool" "$node_bin/node"

    run /usr/bin/timeout --kill-after=0.2s 15s "$ACFS_VERIFY_FIXTURE_ROOT/runner" nvm ''
    assert_success
    assert_output --partial 'returned:0'
    [[ -f "$ACFS_VERIFY_FIXTURE_ROOT/nvm-installer-attempted" ]]
    [[ -f "$ACFS_VERIFY_FIXTURE_ROOT/node-installer-attempted" ]]
    [[ "$(wc -l < "$ACFS_VERIFY_FIXTURE_ROOT/timeouts")" == 2 ]]
    assert_verification_fixture_stopped
}

@test "_ensure_target_nvm_node: rejects a hung Node left by a failed repair" {
    setup_verification_deadline_fixture
    local node_bin="$ACFS_VERIFY_FIXTURE_ROOT/target-home/.nvm/versions/node/v$(_mf_pinned_node)/bin"
    mkdir -p "$node_bin"
    cp "$ACFS_VERIFY_FIXTURE_ROOT/hanging-tool" "$node_bin/node"

    run /usr/bin/timeout --kill-after=0.2s 15s "$ACFS_VERIFY_FIXTURE_ROOT/runner" nvm ''
    assert_equal "$status" 1
    assert_output --partial 'returned:1'
    [[ -f "$ACFS_VERIFY_FIXTURE_ROOT/nvm-installer-attempted" ]]
    [[ -f "$ACFS_VERIFY_FIXTURE_ROOT/node-installer-attempted" ]]
    [[ "$(wc -l < "$ACFS_VERIFY_FIXTURE_ROOT/timeouts")" == 2 ]]
    assert_verification_fixture_stopped
}

@test "acfs_verify_module: earlier failed command cannot be hidden by a successful command" {
    declare -gA ACFS_MODULE_VERIFY_COUNT=( ["mod1"]="2" )
    declare -gA ACFS_MODULE_VERIFY_COMMAND=( ["mod1.0"]=$'false\ntrue' ["mod1.1"]="true" )
    declare -gA ACFS_MODULE_VERIFY_RUN_AS=( ["mod1"]="current" )

    run acfs_verify_module mod1
    assert_failure
}

@test "acfs_should_skip_module: authored verification accepts healthy alternate layouts" {
    declare -gA ACFS_MODULE_INSTALLED_CHECK=( ["mod1"]="false" )
    declare -gA ACFS_MODULE_INSTALLED_CHECK_RUN_AS=( ["mod1"]="current" )
    export ACFS_TEST_RELOCATED_TOOL="$BATS_TEST_TMPDIR/alternate/tool"
    mkdir -p "${ACFS_TEST_RELOCATED_TOOL%/*}"
    printf '#!/bin/sh\nexit 0\n' > "$ACFS_TEST_RELOCATED_TOOL"
    chmod +x "$ACFS_TEST_RELOCATED_TOOL"
    acfs_verify_authored_module() { "$ACFS_TEST_RELOCATED_TOOL" --version; }
    ACFS_FORCE_REINSTALL=false

    run acfs_should_skip_module mod1
    assert_success

    ACFS_FORCE_REINSTALL=true
    run acfs_should_skip_module mod1
    assert_failure

    ACFS_FORCE_REINSTALL=false
    printf '#!/bin/sh\nexit 1\n' > "$ACFS_TEST_RELOCATED_TOOL"
    run acfs_should_skip_module mod1
    assert_failure

    acfs_verify_authored_module() { return 127; }
    run acfs_should_skip_module mod1
    assert_failure
}

@test "acfs_verify_module: dependency repair is observed despite force reinstall" {
    export ACFS_TEST_DEPENDENCY="$BATS_TEST_TMPDIR/dependency-ready"
    declare -gA ACFS_MODULE_VERIFY_COUNT=( ["mod1"]="1" )
    declare -gA ACFS_MODULE_VERIFY_COMMAND=( ["mod1.0"]='test -f "$ACFS_TEST_DEPENDENCY"' )
    declare -gA ACFS_MODULE_VERIFY_RUN_AS=( ["mod1"]="current" )
    ACFS_FORCE_REINSTALL=true

    run acfs_verify_module mod1
    assert_failure

    touch "$ACFS_TEST_DEPENDENCY"
    run acfs_verify_module mod1
    assert_success
}

@test "acfs_verify_module: authored readiness can extend manifest checks without recursion" {
    export ACFS_TEST_DEPENDENCY="$BATS_TEST_TMPDIR/service-ready"
    declare -gA ACFS_MODULE_VERIFY_COUNT=( ["mod1"]="1" )
    declare -gA ACFS_MODULE_VERIFY_COMMAND=( ["mod1.0"]="true" )
    declare -gA ACFS_MODULE_VERIFY_RUN_AS=( ["mod1"]="current" )
    acfs_verify_authored_module() {
        [[ "$1" == "mod1" ]] || return 2
        acfs_verify_module_commands "$1" && test -f "$ACFS_TEST_DEPENDENCY"
    }

    run acfs_verify_module mod1
    assert_failure
    touch "$ACFS_TEST_DEPENDENCY"
    run acfs_verify_module mod1
    assert_success

    ACFS_MODULE_VERIFY_COMMAND[mod1.0]="false"
    run acfs_verify_module mod1
    assert_failure
}

@test "acfs_verify_module: unhandled authored check falls back and unexpected status fails closed" {
    declare -gA ACFS_MODULE_VERIFY_COUNT=( ["mod1"]="1" )
    declare -gA ACFS_MODULE_VERIFY_COMMAND=( ["mod1.0"]="true" )
    declare -gA ACFS_MODULE_VERIFY_RUN_AS=( ["mod1"]="current" )
    acfs_verify_authored_module() { return 2; }

    run acfs_verify_module mod1
    assert_success

    acfs_verify_authored_module() { return 127; }
    run acfs_verify_module mod1
    assert_failure
}

@test "acfs_verify_module: uses authored contexts and fails when privileged execution fails" {
    declare -gA ACFS_MODULE_VERIFY_COUNT=( ["mod1"]="1" )
    declare -gA ACFS_MODULE_VERIFY_COMMAND=( ["mod1.0"]="fixture-check" )
    declare -gA ACFS_MODULE_VERIFY_RUN_AS=( ["mod1"]="root" )
    export ACFS_TEST_VERIFY_CONTEXT="$BATS_TEST_TMPDIR/verify-context"
    run_as_root_shell() { printf 'root:%s\n' "$1" >> "$ACFS_TEST_VERIFY_CONTEXT"; return 1; }
    run_as_target_shell() { printf 'target:%s\n' "$1" >> "$ACFS_TEST_VERIFY_CONTEXT"; }

    run acfs_verify_module mod1
    assert_failure
    [[ "$(cat "$ACFS_TEST_VERIFY_CONTEXT")" == root:*fixture-check* ]]

    ACFS_MODULE_VERIFY_RUN_AS[mod1]="target_user"
    run acfs_verify_module mod1
    assert_success
    [[ "$(tail -n 1 "$ACFS_TEST_VERIFY_CONTEXT")" == target:*fixture-check* ]]

    ACFS_MODULE_VERIFY_RUN_AS[mod1]="invalid"
    run acfs_verify_module mod1
    assert_failure
}

@test "acfs_verify_phase_modules: validates required and explicitly selected optional modules" {
    ACFS_EFFECTIVE_PLAN=(mod1 mod2 mod3)
    declare -gA ACFS_MODULE_PHASE=( ["mod1"]="5" ["mod2"]="5" ["mod3"]="6" )
    declare -gA ACFS_MODULE_OPTIONAL=( ["mod1"]="0" ["mod2"]="1" ["mod3"]="0" )
    declare -gA ACFS_MODULE_VERIFY_COUNT=( ["mod1"]="1" ["mod2"]="1" ["mod3"]="1" )
    declare -gA ACFS_MODULE_VERIFY_COMMAND=( ["mod1.0"]="true" ["mod2.0"]="false" ["mod3.0"]="false" )
    declare -gA ACFS_MODULE_VERIFY_RUN_AS=( ["mod1"]="current" ["mod2"]="current" ["mod3"]="current" )

    run acfs_verify_phase_modules 5
    assert_success
    run acfs_verify_phase_modules 6
    assert_failure

    ACFS_PLAN_REASON[mod2]="explicitly requested"
    run acfs_verify_phase_modules 5
    assert_failure

    ACFS_MODULE_VERIFY_COMMAND[mod2.0]="true"
    run acfs_verify_phase_modules 5
    assert_success
}

@test "acfs_verify_phase_modules: excludes unsupported distro modules and unselected modules" {
    ACFS_EFFECTIVE_PLAN=(mod1)
    declare -gA ACFS_MODULE_PHASE=( ["mod1"]="5" ["mod2"]="5" )
    declare -gA ACFS_MODULE_OPTIONAL=( ["mod1"]="0" ["mod2"]="0" )
    declare -gA ACFS_MODULE_FAMILIES=( ["mod1"]="ubuntu" )
    declare -gA ACFS_MODULE_VERIFY_COUNT=( ["mod1"]="1" ["mod2"]="1" )
    declare -gA ACFS_MODULE_VERIFY_COMMAND=( ["mod1.0"]="false" ["mod2.0"]="false" )
    declare -gA ACFS_MODULE_VERIFY_RUN_AS=( ["mod1"]="current" ["mod2"]="current" )
    ACFS_DISTRO_FAMILY=arch

    run acfs_verify_phase_modules 5
    assert_success
}

@test "acfs_module_is_installed: respects run_as target_user" {
    unset ACFS_MODULE_INSTALLED_CHECK ACFS_MODULE_INSTALLED_CHECK_RUN_AS
    declare -gA ACFS_MODULE_INSTALLED_CHECK=( ["mod1"]="true" )
    declare -gA ACFS_MODULE_INSTALLED_CHECK_RUN_AS=( ["mod1"]="target_user" )

    # Mock run_as_target to just pass through to bash
    # Note: We need to export the function for subshells
    run_as_target() {
        "$@"
    }
    export -f run_as_target

    run acfs_module_is_installed "mod1"
    assert_success
}

@test "install_tailscale: repairs an existing client's service without reinstalling" {
    source_lib tailscale
    export ACFS_TAILSCALE_FIXTURE="$BATS_TEST_TMPDIR/tailscale"
    mkdir -p "$ACFS_TAILSCALE_FIXTURE"
    tailscale() { [[ "$1" == version ]] && printf '1.0.0\n'; }
    _tailscale_has_systemd() { return 0; }
    _tailscale_get_sudo() { printf '\n'; }
    acfs_arch_pkg_install() { touch "$ACFS_TAILSCALE_FIXTURE/reinstalled"; return 1; }
    systemctl() {
        case "$1" in
            is-enabled) test -f "$ACFS_TAILSCALE_FIXTURE/enabled" ;;
            is-active) test -f "$ACFS_TAILSCALE_FIXTURE/active" ;;
            enable)
                [[ "$*" == 'enable --now tailscaled' ]] || return 1
                printf 'enabled\n' >> "$ACFS_TAILSCALE_FIXTURE/service-actions"
                touch "$ACFS_TAILSCALE_FIXTURE/enabled" "$ACFS_TAILSCALE_FIXTURE/active"
                ;;
            *) return 1 ;;
        esac
    }

    run install_tailscale
    assert_success
    [[ ! -e "$ACFS_TAILSCALE_FIXTURE/reinstalled" ]]
    [[ -f "$ACFS_TAILSCALE_FIXTURE/active" ]]

    run install_tailscale
    assert_success
    [[ "$(wc -l < "$ACFS_TAILSCALE_FIXTURE/service-actions")" == 1 ]]
}

@test "install_tailscale: denied privilege remains failed until service setup recovers" {
    source_lib tailscale
    export ACFS_TAILSCALE_FIXTURE="$BATS_TEST_TMPDIR/tailscale"
    export ACFS_TAILSCALE_PRIVILEGE_ALLOWED=false
    mkdir -p "$ACFS_TAILSCALE_FIXTURE"
    tailscale() { [[ "$1" == version ]] && printf '1.0.0\n'; }
    _tailscale_has_systemd() { return 0; }
    _tailscale_get_sudo() { printf 'tailscale_fixture_sudo\n'; }
    tailscale_fixture_sudo() {
        [[ "$ACFS_TAILSCALE_PRIVILEGE_ALLOWED" == true ]] || return 1
        "$@"
    }
    systemctl() {
        case "$1" in
            is-enabled|is-active) test -f "$ACFS_TAILSCALE_FIXTURE/service-ready" ;;
            enable) touch "$ACFS_TAILSCALE_FIXTURE/service-ready" ;;
            *) return 1 ;;
        esac
    }

    run install_tailscale
    assert_failure
    [[ ! -e "$ACFS_TAILSCALE_FIXTURE/service-ready" ]]
    export ACFS_TAILSCALE_PRIVILEGE_ALLOWED=true
    run install_tailscale
    assert_success
    [[ -f "$ACFS_TAILSCALE_FIXTURE/service-ready" ]]
}

@test "install_tailscale: a successful service command must produce a running service" {
    source_lib tailscale
    tailscale() { [[ "$1" == version ]] && printf '1.0.0\n'; }
    _tailscale_has_systemd() { return 0; }
    _tailscale_get_sudo() { printf '\n'; }
    systemctl() { [[ "$1" == enable ]]; }

    run install_tailscale
    assert_failure
    assert_output --partial 'still not enabled and active'
}

@test "install_tailscale: verifies the executable and preserves hosts without systemd" {
    source_lib tailscale
    export ACFS_TAILSCALE_FIXTURE="$BATS_TEST_TMPDIR/tailscale"
    mkdir -p "$ACFS_TAILSCALE_FIXTURE"
    ACFS_DISTRO_FAMILY=arch
    _tailscale_has_systemd() { return 1; }
    _tailscale_get_sudo() { printf '\n'; }
    tailscale() {
        test -f "$ACFS_TAILSCALE_FIXTURE/client-ready" || return 1
        [[ "$1" == version ]] && printf '1.0.0\n'
    }
    acfs_arch_pkg_install() {
        [[ "$1" == tailscale ]] || return 1
        touch "$ACFS_TAILSCALE_FIXTURE/client-ready"
    }
    systemctl() { touch "$ACFS_TAILSCALE_FIXTURE/systemd-called"; return 1; }

    run install_tailscale
    assert_success
    [[ -f "$ACFS_TAILSCALE_FIXTURE/client-ready" ]]
    [[ ! -e "$ACFS_TAILSCALE_FIXTURE/systemd-called" ]]
}

@test "acfs_module_is_installed: target_user checks include ACFS user PATH prefix" {
    unset ACFS_MODULE_INSTALLED_CHECK ACFS_MODULE_INSTALLED_CHECK_RUN_AS
    declare -gA ACFS_MODULE_INSTALLED_CHECK=( ["mod1"]="command -v br" )
    declare -gA ACFS_MODULE_INSTALLED_CHECK_RUN_AS=( ["mod1"]="target_user" )

    export CAPTURE_FILE="$BATS_TEST_TMPDIR/run_as_target_args.txt"
    run_as_target() {
        printf '%s\n' "$*" > "$CAPTURE_FILE"
        return 0
    }
    export -f run_as_target

    run acfs_module_is_installed "mod1"
    assert_success

    local captured
    captured="$(cat "$CAPTURE_FILE")"
    [[ "$captured" == *'_acfs_primary_bin="${ACFS_BIN_DIR:-$HOME/.local/bin}"'* ]] \
        || fail "Expected target-user installed check to compute runtime primary bin, got: $captured"
    [[ "$captured" == *'export PATH="${_acfs_primary_bin}:$HOME/.local/bin:$HOME/.acfs/bin:$HOME/.cargo/bin:$HOME/.bun/bin:$HOME/.atuin/bin:$HOME/go/bin:$PATH"'* ]] \
        || fail "Expected target-user installed check to extend PATH, got: $captured"
    [[ "$captured" == *' --kill-after=2s 120s '* ]] \
        || fail "Expected target-user installed check to enforce its deadline, got: $captured"
    [[ "$captured" == *'command\ -v\ br'* ]] \
        || fail "Expected target-user installed check to pass its command as quoted data, got: $captured"
}

@test "acfs_module_is_installed: target_user checks fail closed without run_as_target" {
    unset ACFS_MODULE_INSTALLED_CHECK ACFS_MODULE_INSTALLED_CHECK_RUN_AS
    declare -gA ACFS_MODULE_INSTALLED_CHECK=( ["mod1"]="command -v false-positive-tool" )
    declare -gA ACFS_MODULE_INSTALLED_CHECK_RUN_AS=( ["mod1"]="target_user" )

    export TARGET_USER="ubuntu"
    export TARGET_HOME="$BATS_TEST_TMPDIR/target-home"
    export ACFS_BIN_DIR="$TARGET_HOME/.local/bin"
    mkdir -p "$ACFS_BIN_DIR" "$BATS_TEST_TMPDIR/global-bin"

    cat > "$BATS_TEST_TMPDIR/global-bin/false-positive-tool" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
    chmod +x "$BATS_TEST_TMPDIR/global-bin/false-positive-tool"
    export PATH="$BATS_TEST_TMPDIR/global-bin:/usr/bin:/bin"

    unset -f run_as_target

    run acfs_module_is_installed "mod1"
    assert_failure
}

@test "acfs_module_is_installed: root checks fail closed without sudo" {
    unset ACFS_MODULE_INSTALLED_CHECK ACFS_MODULE_INSTALLED_CHECK_RUN_AS
    declare -gA ACFS_MODULE_INSTALLED_CHECK=( ["mod1"]="command -v false-positive-root-tool" )
    declare -gA ACFS_MODULE_INSTALLED_CHECK_RUN_AS=( ["mod1"]="root" )
    local original_path="$PATH"

    mkdir -p "$BATS_TEST_TMPDIR/global-bin"
    cat > "$BATS_TEST_TMPDIR/global-bin/bash" <<'EOF'
#!/usr/bin/env bash
exec /bin/bash "$@"
EOF
    chmod +x "$BATS_TEST_TMPDIR/global-bin/bash"

    cat > "$BATS_TEST_TMPDIR/global-bin/false-positive-root-tool" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
    chmod +x "$BATS_TEST_TMPDIR/global-bin/false-positive-root-tool"
    export PATH="$BATS_TEST_TMPDIR/global-bin"

    run acfs_module_is_installed "mod1"
    export PATH="$original_path"
    assert_failure
}

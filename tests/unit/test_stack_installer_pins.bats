#!/usr/bin/env bats
#
# mac-flywheel local: scripts/lib/stack.sh ran verified installers without the
# installer pins in security.sh (ACFS_INSTALLER_PIN_ARGS, ACFS_INSTALLER_PIN_ENV).
# install.sh hands MCP Agent Mail to stack.sh's install_mcp_agent_mail, so its
# installer never got `--version v0.3.40` and resolved releases/latest: v0.3.41
# once that was published (2026-11-21), failing the e2e's version gate on
# 2026-12-01. These tests run the shipped _stack_run_verified_installer_with_env
# with the real security.sh pin tables and capture the command it would run.

setup() {
    PROJECT_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
    STACK_SH="$PROJECT_ROOT/scripts/lib/stack.sh"

    # The real pin tables and pin helpers.
    # shellcheck source=/dev/null
    source "$PROJECT_ROOT/scripts/lib/security.sh" >/dev/null 2>&1 || true
    declare -F acfs_installer_args_with_pins >/dev/null
    declare -F acfs_installer_pin_env >/dev/null

    eval "$(sed -n '/^_stack_run_verified_installer_with_env() {$/,/^}$/p' "$STACK_SH")"
    [[ "$(type -t _stack_run_verified_installer_with_env)" == "function" ]]

    STACK_SCRIPT_DIR="$PROJECT_ROOT/scripts/lib"
    _stack_require_security() { return 0; }
    get_checksum() { printf '%064d\n' 0; }
    WARNINGS=""
    log_warn() { WARNINGS+="$*"$'\n'; }
    RAN=""
    _stack_run_as_user() { RAN="$1"; }
}

@test "Agent Mail's installer gets its pinned --version ahead of the call site's arguments" {
    _stack_run_verified_installer_with_env mcp_agent_mail $'AM_INSTALL_SKIP_MCP_SETUP=1\nAM_INSTALL_SKIP_REMOTE_HTTP_READINESS=1' \
        --dest /home/u/mcp_agent_mail --yes

    [[ "$RAN" == *"mcp_agent_mail --version v0.3.40 --dest /home/u/mcp_agent_mail --yes" ]]
    [[ "$RAN" == *"AM_INSTALL_SKIP_MCP_SETUP=1 "* ]]
}

@test "an env-pinned installer gets its pinned environment next to the call site's" {
    _stack_run_verified_installer_with_env ru "RU_NON_INTERACTIVE=1"

    [[ "$RAN" == *"RU_NON_INTERACTIVE=1 "* ]]
    [[ "$RAN" == *"RU_INSTALLER_NO_SELF_REFRESH=1 "* ]]
    [[ "$RAN" == *"RU_VERSION=1.7.0 "* ]]
}

@test "a call site that sets a pinned argument itself is refused, not run" {
    run _stack_run_verified_installer_with_env mcp_agent_mail "" --version v0.3.41 --yes
    [ "$status" -ne 0 ]
    [ -z "$RAN" ]
}

@test "a call site that sets a pinned variable itself is refused, not run" {
    run _stack_run_verified_installer_with_env ru $'RU_NON_INTERACTIVE=1\nRU_VERSION=9.9.9'
    [ "$status" -ne 0 ]
    [ -z "$RAN" ]
}

@test "an installer with no pins runs with exactly the call site's arguments" {
    KNOWN_INSTALLERS[unpinned_fixture]="https://example.invalid/install.sh"

    _stack_run_verified_installer_with_env unpinned_fixture "" --yes

    [[ "$RAN" == *"unpinned_fixture --yes" ]]
}

@test "install.sh hands Agent Mail to stack.sh, so stack.sh is where its pin must apply" {
    local section=""
    section="$(sed -n '/^    # MCP Agent Mail$/,/install_mcp_agent_mail ||/p' "$PROJECT_ROOT/install.sh")"
    [[ "$section" == *'source "$ACFS_LIB_DIR/stack.sh"'* ]]
    [[ "$section" == *"install_mcp_agent_mail ||"* ]]
}

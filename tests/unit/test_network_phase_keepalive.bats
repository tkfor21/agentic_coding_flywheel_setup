#!/usr/bin/env bats
#
# mac-flywheel local (mac-flywheel#120): on a fresh install the network category takes install.sh's legacy path,
# which installed only Tailscale. network.ssh_keepalive (optional, enabled by default) never ran, so sshd had no
# ClientAliveInterval until a later --resume ran the module's generated installer. These tests run the shipped
# install_cli_tools with its helpers stubbed.

setup() {
    PROJECT_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
    eval "$(sed -n '/^install_cli_tools() {$/,/^}$/p' "$PROJECT_ROOT/install.sh")"
    [[ "$(type -t install_cli_tools)" == "function" ]]

    SELECTED=(network.tailscale network.ssh_keepalive)
    ALREADY=()
    GENERATED_CATEGORIES=()
    CALLS=()
    KEEPALIVE_RC=0
    acfs_legacy_module_selected() { [[ " ${SELECTED[*]} " == *" $1 "* ]]; }
    acfs_should_skip_module() { [[ " ${ALREADY[*]} " == *" $1 "* ]]; }
    acfs_use_generated_category() { [[ " ${GENERATED_CATEGORIES[*]} " == *" $1 "* ]]; }
    acfs_run_generated_category_phase() { CALLS+=("generated:$1"); }
    acfs_legacy_module_is_required() { return 1; }
    acfs_try_module_step() { CALLS+=("step:$1"); shift 2; "$@"; }
    install_tailscale() { CALLS+=(tailscale); }
    acfs_generated_install_network_ssh_keepalive() { CALLS+=(keepalive); return "$KEEPALIVE_RC"; }
    install_cli_tools_legacy_modern() { :; }
    install_cli_tools_legacy_lazygit() { :; }
    install_cli_tools_legacy_lazydocker() { :; }
    set_phase() { :; }
    log_step() { :; }
    log_detail() { :; }
    log_success() { :; }
    WARNINGS=""
    log_warn() { WARNINGS+="$*"$'\n'; }
}

@test "a fresh legacy install applies SSH keepalive through its generated installer (#120)" {
    install_cli_tools

    [[ " ${CALLS[*]} " == *" step:network.ssh_keepalive keepalive "* ]]
    [[ " ${CALLS[*]} " == *" tailscale "* ]]
}

@test "SSH keepalive that isn't selected (--skip) is left alone" {
    SELECTED=(network.tailscale)

    install_cli_tools

    [[ " ${CALLS[*]} " != *"keepalive"* ]]
}

@test "SSH keepalive already configured is not run again" {
    ALREADY=(network.ssh_keepalive)

    install_cli_tools

    [[ " ${CALLS[*]} " != *" keepalive "* ]]
}

@test "an SSH keepalive failure warns but doesn't fail the phase (the module is optional)" {
    KEEPALIVE_RC=1

    run install_cli_tools
    [ "$status" -eq 0 ]
}

@test "SSH keepalive still runs when Tailscale isn't selected" {
    SELECTED=(network.ssh_keepalive)

    install_cli_tools

    [[ " ${CALLS[*]} " == *" keepalive "* ]]
    [[ " ${CALLS[*]} " != *" tailscale "* ]]
}

@test "the generated network category path is unchanged" {
    GENERATED_CATEGORIES=(network)

    install_cli_tools

    [[ " ${CALLS[*]} " == *" generated:network "* ]]
    [[ " ${CALLS[*]} " != *" keepalive "* ]]
}

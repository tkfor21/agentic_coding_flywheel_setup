#!/usr/bin/env bats
#
# mac-flywheel local (mac-flywheel#117): the install clones Powerlevel10k and the
# zsh plugins at the commits frozen in security.sh ACFS_SHELL_GIT_PINS, never at
# a live default branch. These tests run the shipped install.sh helper against a
# local publisher repository and check that the manifest's copy of the clone
# steps uses the same commits.

setup() {
    PROJECT_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
    INSTALL_SH="$PROJECT_ROOT/install.sh"
    MANIFEST="$PROJECT_ROOT/acfs.manifest.yaml"
    SECURITY_SH="$PROJECT_ROOT/scripts/lib/security.sh"

    eval "$(sed -n '/^acfs_clone_shell_addon_at_pin() {$/,/^}$/p' "$INSTALL_SH")"
    [[ "$(type -t acfs_clone_shell_addon_at_pin)" == "function" ]]

    TEST_HOME="$(mktemp -d)"
    export HOME="$TEST_HOME"
    export GIT_CONFIG_GLOBAL="$HOME/gitconfig"
    git config --global user.name fixture
    git config --global user.email fixture@example.invalid
    git config --global init.defaultBranch main

    PUB="$HOME/publisher"
    git init -q "$PUB"
    printf 'one\n' > "$PUB/f.txt"
    git -C "$PUB" add f.txt
    git -C "$PUB" commit -qm one
    V1="$(git -C "$PUB" rev-parse HEAD)"
    printf 'two\n' > "$PUB/f.txt"
    git -C "$PUB" commit -qam two

    run_as_target() { "$@"; }
    ERRORS=""
    log_error() { ERRORS+="$*"$'\n'; }
}

teardown() {
    rm -rf "$TEST_HOME"
}

@test "clones at the frozen commit, not the publisher's newest one" {
    declare -gA ACFS_SHELL_GIT_PINS=([p10k]="$V1")

    acfs_clone_shell_addon_at_pin p10k "file://$PUB" "$HOME/p10k"

    [ "$(git -C "$HOME/p10k" rev-parse HEAD)" = "$V1" ]
    [ "$(cat "$HOME/p10k/f.txt")" = "one" ]
    [ "$(git -C "$HOME/p10k" remote get-url origin)" = "file://$PUB" ]
}

@test "refuses an add-on with no frozen commit, or a branch name, and creates nothing" {
    declare -gA ACFS_SHELL_GIT_PINS=([p10k]="master")

    run acfs_clone_shell_addon_at_pin p10k "file://$PUB" "$HOME/p10k"
    [ "$status" -ne 0 ]
    [ ! -e "$HOME/p10k" ]

    run acfs_clone_shell_addon_at_pin zsh-completions "file://$PUB" "$HOME/plugin"
    [ "$status" -ne 0 ]
    [ ! -e "$HOME/plugin" ]
}

@test "a commit the publisher doesn't have fails and leaves no half-made checkout" {
    declare -gA ACFS_SHELL_GIT_PINS=([p10k]="0123456789abcdef0123456789abcdef01234567")

    run acfs_clone_shell_addon_at_pin p10k "file://$PUB" "$HOME/p10k"
    [ "$status" -ne 0 ]
    [ ! -e "$HOME/p10k" ]
    [ -z "$(find "$HOME" -maxdepth 1 -name 'p10k*')" ]
}

@test "install.sh clones Powerlevel10k and the plugins only through the pinned helper" {
    local body=""
    body="$(sed -n '/^setup_shell_legacy_omz() {$/,/^}$/p' "$INSTALL_SH")"
    [[ -n "$body" ]]
    [[ "$body" != *"git clone"* ]]
    [[ "$body" == *"acfs_clone_shell_addon_at_pin p10k "* ]]
    [[ "$body" == *"acfs_clone_shell_addon_at_pin zsh-autosuggestions "* ]]
    [[ "$body" == *"acfs_clone_shell_addon_at_pin zsh-syntax-highlighting "* ]]
}

@test "the manifest's shell.omz module fetches the same frozen commits as security.sh" {
    local module="" key="" repo="" pin=""
    module="$(awk '/^  - id: shell\.omz$/{on=1; print; next} on && /^  - id: /{exit} on{print}' "$MANIFEST")"
    [[ -n "$module" ]]
    [[ "$module" != *"git clone"* ]]
    while read -r key repo; do
        pin="$(bash -c 'source "$1" >/dev/null 2>&1; printf "%s" "${ACFS_SHELL_GIT_PINS[$2]:-}"' _ "$SECURITY_SH" "$key")"
        [[ "$pin" =~ ^[0-9a-f]{40}$ ]]
        [[ "$module" == *"$repo"* ]]
        [[ "$module" == *"fetch -q --no-tags --depth 1 origin $pin"* ]]
        [[ "$module" == *"checkout -q --detach $pin"* ]]
    done <<'PINS'
p10k https://github.com/romkatv/powerlevel10k.git
zsh-autosuggestions https://github.com/zsh-users/zsh-autosuggestions.git
zsh-syntax-highlighting https://github.com/zsh-users/zsh-syntax-highlighting.git
PINS
}

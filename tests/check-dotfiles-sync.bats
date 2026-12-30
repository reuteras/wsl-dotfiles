#!/usr/bin/env bats
# Tests for check-dotfiles-sync.sh. Each test has its own two repositories,
# dotfiles and here, that start with the same shared files.

setup() {
    export HOME=$BATS_TEST_TMPDIR GIT_CONFIG_GLOBAL=$BATS_TEST_TMPDIR/gitconfig
    export GIT_CONFIG_SYSTEM=/dev/null
    git config --global user.name test
    git config --global user.email test@example.com
    git config --global init.defaultBranch main
    DOTFILES=$BATS_TEST_TMPDIR/dotfiles
    HERE=$BATS_TEST_TMPDIR/here
    mkdir -p "$DOTFILES/tmux"
    seq 9 >"$DOTFILES/zshrc"
    echo "set -g mouse on" >"$DOTFILES/tmux/a.conf"
    echo readme >"$DOTFILES/README.md"
    git -C "$DOTFILES" init -q
    commit "$DOTFILES" first
    cp -R "$DOTFILES" "$HERE"
    rm -rf "$HERE/.git"
    cp "$BATS_TEST_DIRNAME/../check-dotfiles-sync.sh" "$HERE/"
    git -C "$HERE" init -q
    commit "$HERE" first
    run_sync --set-base
    FIRST=$(head_of "$DOTFILES")
}

commit() {
    git -C "$1" add -A
    git -C "$1" commit -q -m "$2"
}

head_of() { git -C "$1" rev-parse HEAD; }
base() { cat "$HERE/.dotfiles-sync-base"; }
run_sync() { run "$HERE/check-dotfiles-sync.sh" "$@"; }

# answer TEXT: run the script in a terminal and type TEXT.
answer() {
    run script -qec "$HERE/check-dotfiles-sync.sh" /dev/null < <(printf '%s' "$1")
}

# in_dotfiles SED-SCRIPT: change zshrc in dotfiles and commit it.
in_dotfiles() {
    sed -i "$1" "$DOTFILES/zshrc"
    commit "$DOTFILES" "change zshrc"
}

base_moved() { [ "$(base)" = "$(head_of "$DOTFILES")" ]; }
base_kept() { [ "$(base)" = "$FIRST" ]; }

@test "--set-base records HEAD in dotfiles" {
    base_moved
    in_dotfiles s/1/one/
    run_sync --set-base
    [ "$status" -eq 0 ]
    [[ "$output" == "Base set to dotfiles "*" change zshrc" ]]
    [ "${#lines[@]}" -eq 1 ]
    base_moved
    [ "$(head -n 1 "$HERE/zshrc")" = 1 ]
}

@test "no changes in dotfiles" {
    run_sync
    [ "$status" -eq 0 ]
    [[ "$output" == "Up to date: "* ]]
}

@test "changes on both sides are merged" {
    in_dotfiles s/1/one/
    sed -i s/9/nine/ "$HERE/zshrc"
    run_sync -y
    [ "$status" -eq 0 ]
    [ "$(cat "$HERE/zshrc")" = "one
$(seq 2 8)
nine" ]
    [[ "$output" == *"Applied 1, declined 0, conflicts 0, notes 0."* ]]
    [[ "$output" == *"changes made only here (-l to see them): zshrc"* ]]
    base_moved
}

@test "a conflict changes nothing in the file and keeps the base" {
    in_dotfiles s/1/one/
    echo more >>"$DOTFILES/tmux/a.conf"
    commit "$DOTFILES" more
    sed -i s/1/uno/ "$HERE/zshrc"
    cp "$HERE/zshrc" "$BATS_TEST_TMPDIR/before"
    run_sync -y
    [ "$status" -eq 1 ]
    [[ "$output" == *"CONFLICT: zshrc, 1 conflicting change(s)"* ]]
    [[ "$output" == *"Applied 1, declined 0, conflicts 1, notes 0."* ]]
    cmp "$HERE/zshrc" "$BATS_TEST_TMPDIR/before"
    cmp "$HERE/tmux/a.conf" "$DOTFILES/tmux/a.conf"
    base_kept
}

@test "a dry run writes nothing" {
    in_dotfiles s/1/one/
    echo new >"$DOTFILES/tmux/b.conf"
    commit "$DOTFILES" "new file"
    run_sync -n
    [ "$status" -eq 0 ]
    [[ "$output" == *"+one"* ]]
    [[ "$output" == *"Would apply 2, conflicts 0, notes 0."* ]]
    [ "$(git -C "$HERE" status --porcelain)" = "?? .dotfiles-sync-base" ]
    base_kept
}

@test "new files are added with their mode, others are not" {
    mkdir "$DOTFILES/nvim"
    echo a >"$DOTFILES/nvim/init.lua"
    echo b >"$DOTFILES/tmux/run"
    chmod +x "$DOTFILES/tmux/run"
    echo c >"$DOTFILES/tmux/hz.conf"
    echo changed >"$DOTFILES/README.md"
    commit "$DOTFILES" "new files"
    run_sync -y
    [ "$status" -eq 0 ]
    [ "$(cat "$HERE/nvim/init.lua")" = a ]
    [ ! -x "$HERE/nvim/init.lua" ]
    [ -x "$HERE/tmux/run" ]
    [ ! -e "$HERE/tmux/hz.conf" ]
    [ "$(cat "$HERE/README.md")" = readme ]
    base_moved
}

@test "the mode of a changed file is kept" {
    chmod +x "$HERE/zshrc"
    in_dotfiles s/1/one/
    run_sync -y
    [ -x "$HERE/zshrc" ]
}

@test "a file removed in dotfiles stays, with a note" {
    git -C "$DOTFILES" rm -q tmux/a.conf
    commit "$DOTFILES" remove
    run_sync -y
    [ "$status" -eq 0 ]
    [[ "$output" == *"tmux/a.conf was removed in dotfiles."*"notes 1."* ]]
    [ -f "$HERE/tmux/a.conf" ]
    base_moved
}

@test "a file removed here but changed in dotfiles is a conflict" {
    rm "$HERE/zshrc"
    in_dotfiles s/1/one/
    run_sync -y
    [ "$status" -eq 1 ]
    [[ "$output" == *"CONFLICT: zshrc was removed here"* ]]
    [ ! -e "$HERE/zshrc" ]
    base_kept
}

@test "a file removed here and unchanged in dotfiles stays removed" {
    rm "$HERE/tmux/a.conf"
    in_dotfiles s/1/one/
    run_sync -y
    [ "$status" -eq 0 ]
    [ ! -e "$HERE/tmux/a.conf" ]
}

@test "declined changes stay out for good" {
    in_dotfiles s/1/one/
    echo new >"$DOTFILES/tmux/b.conf"
    commit "$DOTFILES" "new file"
    answer $'n\nn\n'
    [ "$status" -eq 0 ]
    [[ "$output" == *"Applied 0, declined 2, conflicts 0, notes 0."* ]]
    base_moved
    in_dotfiles s/9/nine/
    run_sync -y
    [ "$(cat "$HERE/zshrc")" = "$(seq 8)
nine" ]
    [ ! -e "$HERE/tmux/b.conf" ]
}

@test "quitting keeps what was applied and does not move the base" {
    in_dotfiles s/1/one/
    echo more >>"$DOTFILES/tmux/a.conf"
    commit "$DOTFILES" more
    answer $'y\nq\n'
    [ "$status" -eq 1 ]
    [[ "$output" == *"Stopped."* ]]
    cmp "$HERE/tmux/a.conf" "$DOTFILES/tmux/a.conf"
    [ "$(head -n 1 "$HERE/zshrc")" = 1 ]
    base_kept
}

@test "only committed content is used, and dotfiles is not changed" {
    in_dotfiles s/1/one/
    sed -i s/2/two/ "$DOTFILES/zshrc"
    run_sync -y
    [ "$status" -eq 0 ]
    [[ "$output" == *"dotfiles has uncommitted changes"* ]]
    [ "$(sed -n 1,2p "$HERE/zshrc")" = "one
2" ]
    [ "$(git -C "$DOTFILES" status --porcelain)" = " M zshrc" ]
}

@test "-l shows changes made here" {
    sed -i s/9/nine/ "$HERE/zshrc"
    run_sync -l
    [ "$status" -eq 0 ]
    [[ "$output" == *"zshrc: differs from dotfiles"*"-9"*"+nine"* ]]
    [[ "$output" != *"tmux/a.conf"* ]]
}

@test "a note when dotfiles is behind its upstream" {
    git clone -q "$DOTFILES" "$BATS_TEST_TMPDIR/clone"
    in_dotfiles s/1/one/
    mv "$DOTFILES" "$BATS_TEST_TMPDIR/upstream"
    mv "$BATS_TEST_TMPDIR/clone" "$DOTFILES"
    git -C "$DOTFILES" fetch -q "$BATS_TEST_TMPDIR/upstream" main:refs/remotes/origin/main
    run_sync
    [ "$status" -eq 0 ]
    [[ "$output" == *"dotfiles is 1 commit(s) behind its upstream"* ]]
}

@test "errors: option, dotfiles, base file and base commit" {
    run_sync --unknown
    [ "$status" -eq 1 ]
    [[ "$output" == "Unknown option: --unknown" ]]
    echo 1234567890123456789012345678901234567890 >"$HERE/.dotfiles-sync-base"
    run_sync
    [ "$status" -eq 1 ]
    [[ "$output" == *"is not in $DOTFILES"* ]]
    rm "$HERE/.dotfiles-sync-base"
    run_sync
    [ "$status" -eq 1 ]
    [[ "$output" == *"--set-base"* ]]
    mv "$DOTFILES" "$DOTFILES.away"
    run_sync
    [ "$status" -eq 1 ]
    [[ "$output" == "Could not find sibling dotfiles repo"* ]]
}

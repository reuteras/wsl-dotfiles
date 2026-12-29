#!/bin/bash
#
# Bring changes made in the sibling ../dotfiles repo into this repo with a
# three-way merge, so that changes made only here are kept.
#
# .dotfiles-sync-base holds the dotfiles commit of the last sync. For each
# shared file, the changes dotfiles made since that commit are merged into the
# copy here with `git merge-file`. If the same lines changed on both sides,
# that is a conflict: the file is left alone and the base does not move.
# A change you decline is kept out for good once the base moves.
#
# Only committed content in dotfiles is used, and nothing is written there.
#
# Usage: ./check-dotfiles-sync.sh [-n] [-y] [-l] [--set-base]
#   -n, --dry-run   show what would change, write nothing
#   -y, --yes       apply every clean merge without asking
#   -l, --local     also show where files here differ from dotfiles because
#                   of changes made here (candidates to send back)
#   --set-base      record dotfiles HEAD as the base and exit; use it after
#                   making the files match by hand

set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SOURCE_DIR="$(cd "$SCRIPT_DIR/../dotfiles" 2>/dev/null && pwd)"
BASE_FILE="$SCRIPT_DIR/.dotfiles-sync-base"

# Files and directories shared with dotfiles. Everything else is specific to
# this repo and is never touched.
SYNC_PATHS=(fzf.zsh nvim starship.toml tmux tmux.conf zshrc)

# Files under SYNC_PATHS that are only wanted in dotfiles.
DOTFILES_ONLY=(nvim/lua/plugins/obsidian.lua tmux/hz.conf tmux/runner.conf)

die() {
    echo "$*" >&2
    exit 1
}

ASSUME_YES=0
DRY_RUN=0
SHOW_LOCAL=0
SET_BASE=0

for arg in "$@"; do
    case "$arg" in
    -y | --yes) ASSUME_YES=1 ;;
    -n | --dry-run) DRY_RUN=1 ;;
    -l | --local) SHOW_LOCAL=1 ;;
    --set-base) SET_BASE=1 ;;
    -h | --help)
        sed -n '3,/^$/s/^# \{0,1\}//p' "$0"
        exit 0
        ;;
    *) die "Unknown option: $arg" ;;
    esac
done

[[ -n "$SOURCE_DIR" ]] || die "Could not find sibling dotfiles repo at $SCRIPT_DIR/../dotfiles"

src_git() { git -C "$SOURCE_DIR" "$@"; }

HEAD_SHA=$(src_git rev-parse --verify -q HEAD) || die "Cannot read HEAD in $SOURCE_DIR"

if [[ $SET_BASE -eq 1 ]]; then
    echo "$HEAD_SHA" >"$BASE_FILE"
    echo "Base set to dotfiles $(src_git log -1 --format='%h %s' "$HEAD_SHA")"
    exit 0
fi

[[ -f "$BASE_FILE" ]] || die "No $BASE_FILE. Make the shared files match by hand, then run $0 --set-base"
BASE_SHA=$(tr -d '[:space:]' <"$BASE_FILE")
src_git cat-file -e "$BASE_SHA^{commit}" 2>/dev/null ||
    die "Base commit $BASE_SHA is not in $SOURCE_DIR. Try: git -C $SOURCE_DIR fetch"

if [[ -n "$(src_git status --porcelain -- "${SYNC_PATHS[@]}")" ]]; then
    echo "Note: dotfiles has uncommitted changes in shared files. Only committed content is used."
fi

behind=$(src_git rev-list --count 'HEAD..@{upstream}' 2>/dev/null || echo 0)
if [[ "$behind" -gt 0 ]]; then
    echo "Note: dotfiles is $behind commit(s) behind its upstream. Run: git -C $SOURCE_DIR pull"
fi

if [[ "$BASE_SHA" == "$HEAD_SHA" ]]; then
    echo "Up to date: dotfiles is still at $(src_git log -1 --format='%h %s' "$HEAD_SHA")"
    [[ $SHOW_LOCAL -eq 1 ]] || exit 0
else
    echo "Merging dotfiles changes $(src_git rev-parse --short "$BASE_SHA")..$(src_git rev-parse --short "$HEAD_SHA")"
fi

TMP=$(mktemp -d) || die "mktemp failed"
trap 'rm -rf "$TMP"' EXIT

is_dotfiles_only() {
    local f
    for f in "${DOTFILES_ONLY[@]}"; do
        [[ "$f" == "$1" ]] && return 0
    done
    return 1
}

# Write the file at commit $1, path $2 to $3. Returns 1 (and an empty $3) if
# the commit has no regular file there.
blob() {
    local mode
    mode=$(src_git ls-tree "$1" -- "$2" | cut -c1-6)
    if [[ "$mode" != 100644 && "$mode" != 100755 ]]; then
        : >"$3"
        return 1
    fi
    src_git cat-file blob "$1:$2" >"$3"
}

# Unified diff of file $1 against file $2, labelled $3 and $4.
show_diff() {
    diff -u --label "$3" --label "$4" -- "$1" "$2"
}

# Ask about one change. Sets REPLY to y, n, q or d (dry run).
ask() {
    if [[ $DRY_RUN -eq 1 ]]; then
        REPLY=d
    elif [[ $ASSUME_YES -eq 1 ]]; then
        REPLY=y
    else
        read -r -p "$1 [y]es / [n]o, keep it out / [q]uit without moving the base: " REPLY </dev/tty
        case "$REPLY" in
        [Yy]*) REPLY=y ;;
        [Qq]*) REPLY=q ;;
        *) REPLY=n ;;
        esac
    fi
}

quit() {
    echo "Stopped. Changes already applied stay, the base did not move."
    exit 1
}

applied=0
would_apply=0
declined=0
conflicts=0
notes=0
local_only=()

# Every shared file in dotfiles (now and at the base) and here.
all_files() {
    src_git ls-tree -r --name-only "$HEAD_SHA" -- "${SYNC_PATHS[@]}"
    src_git ls-tree -r --name-only "$BASE_SHA" -- "${SYNC_PATHS[@]}"
    git -C "$SCRIPT_DIR" ls-files -- "${SYNC_PATHS[@]}"
}

while IFS= read -r rel; do
    is_dotfiles_only "$rel" && continue

    ours="$SCRIPT_DIR/$rel"
    base="$TMP/base"
    theirs="$TMP/theirs"
    merged="$TMP/merged"
    blob "$BASE_SHA" "$rel" "$base" && has_base=1 || has_base=0
    blob "$HEAD_SHA" "$rel" "$theirs" && has_theirs=1 || has_theirs=0
    [[ -f "$ours" ]] && has_ours=1 || has_ours=0

    if [[ $has_base -eq $has_theirs ]] && cmp -s "$base" "$theirs"; then
        # dotfiles did not change this file since the base.
        :
    elif [[ $has_theirs -eq 0 ]]; then
        if [[ $has_ours -eq 1 ]]; then
            echo
            echo "=== $rel was removed in dotfiles. Remove it here by hand if it should go."
            notes=$((notes + 1))
        fi
    elif [[ $has_ours -eq 0 ]]; then
        echo
        if [[ $has_base -eq 1 ]]; then
            echo "=== CONFLICT: $rel was removed here but changed in dotfiles. Resolve by hand."
            conflicts=$((conflicts + 1))
        else
            echo "=== $rel is new in dotfiles ($(wc -l <"$theirs" | tr -d ' ') lines)"
            ask "Add $rel?"
            case "$REPLY" in
            y)
                mkdir -p "$(dirname "$ours")"
                cp "$theirs" "$ours"
                [[ "$(src_git ls-tree "$HEAD_SHA" -- "$rel" | cut -c1-6)" == 100755 ]] && chmod +x "$ours"
                echo "Added $rel"
                applied=$((applied + 1))
                ;;
            q) quit ;;
            d) would_apply=$((would_apply + 1)) ;;
            *) declined=$((declined + 1)) ;;
            esac
        fi
    else
        cp "$ours" "$merged"
        git merge-file -q -L here -L base -L dotfiles "$merged" "$base" "$theirs"
        rc=$?
        if [[ $rc -gt 127 ]]; then
            die "git merge-file failed on $rel"
        elif [[ $rc -gt 0 ]]; then
            echo
            echo "=== CONFLICT: $rel, $rc conflicting change(s). The file is not changed."
            echo "What a merge would give (with conflict markers):"
            show_diff "$ours" "$merged" "here/$rel" "merged/$rel"
            conflicts=$((conflicts + 1))
        elif ! cmp -s "$ours" "$merged"; then
            echo
            echo "=== $rel: changes from dotfiles"
            show_diff "$ours" "$merged" "here/$rel" "merged/$rel"
            ask "Apply to $rel?"
            case "$REPLY" in
            y)
                cat "$merged" >"$ours"
                echo "Updated $rel"
                applied=$((applied + 1))
                ;;
            q) quit ;;
            d) would_apply=$((would_apply + 1)) ;;
            *) declined=$((declined + 1)) ;;
            esac
        fi
    fi

    if [[ $has_theirs -eq 1 && -f "$ours" ]] && ! cmp -s "$theirs" "$ours"; then
        local_only+=("$rel")
    fi
done < <(all_files | sort -u)

if [[ ${#local_only[@]} -gt 0 ]]; then
    echo
    if [[ $SHOW_LOCAL -eq 1 ]]; then
        for rel in "${local_only[@]}"; do
            echo "=== $rel: differs from dotfiles (dotfiles -> here)"
            blob "$HEAD_SHA" "$rel" "$TMP/theirs"
            show_diff "$TMP/theirs" "$SCRIPT_DIR/$rel" "dotfiles/$rel" "here/$rel"
        done
    else
        echo "Left as is, with changes made only here (-l to see them): ${local_only[*]}"
    fi
fi

[[ "$BASE_SHA" == "$HEAD_SHA" ]] && exit 0

echo
if [[ $DRY_RUN -eq 1 ]]; then
    echo "Dry run, nothing written. Would apply $would_apply, conflicts $conflicts, notes $notes."
    exit 0
fi
echo "Applied $applied, declined $declined, conflicts $conflicts, notes $notes."

if [[ $conflicts -gt 0 ]]; then
    echo "The base did not move. Resolve the conflicts by hand, then run $0 --set-base"
    exit 1
elif [[ "$BASE_SHA" != "$HEAD_SHA" ]]; then
    echo "$HEAD_SHA" >"$BASE_FILE"
    echo "Base moved to dotfiles $(src_git log -1 --format='%h %s' "$HEAD_SHA")."
    echo "Commit .dotfiles-sync-base together with the synced files."
fi

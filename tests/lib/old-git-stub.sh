# shellcheck shell=bash
# old-git-stub.sh — a `git` that lacks `rev-parse --path-format` (#1551).
#
# Reproduces git < 2.31, measured on a real 2.30.9: rev-parse ECHOES the option it
# does not know, answers the rest of the command as if it were absent (so
# --git-common-dir may be relative), and exits 0. Outside a repo it still dies 128
# with nothing on stdout. Every other command goes to the real git.
#
# Callers must unset BASH_ENV for the process under test: a profile it sources can
# restore PATH, and the stub is then bypassed and the test proves nothing.

# write_old_git_stub <bin-dir> — install the stub as <bin-dir>/git.
write_old_git_stub() {
    local bin="$1" real
    real="$(command -v git)" || return 1
    command mkdir -p "$bin" || return 1
    command rm -f "$bin/git"
    {
        command printf '#!%s\nreal=%q\n' "$BASH" "$real"
        command cat <<'STUB'
opt=""
args=()
for a in "$@"; do
    case "$a" in
        --path-format=*) opt="$a" ;;
        *) args+=("$a") ;;
    esac
done
[ -n "$opt" ] || exec "$real" "$@"
out="$("$real" "${args[@]}")" || exit $?
printf '%s\n' "$opt"
[ -z "$out" ] || printf '%s\n' "$out"
STUB
    } >"$bin/git"
    command chmod +x "$bin/git"
}

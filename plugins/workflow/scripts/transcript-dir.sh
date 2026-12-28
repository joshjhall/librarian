# shellcheck shell=bash
# transcript-dir.sh — where Claude Code keeps the transcripts of a directory (#1786).
#
# Sourced, not executed. transcript_dirs.py is the Python version, and
# tests/python/test_transcript_dirs.py holds both to the same answers.
#
# The rule was measured with Claude Code 2.1.358, by running it in directories with
# odd names. To measure it again, run `claude -p hi` in one with CLAUDE_CONFIG_DIR
# set to an empty directory, and look in its projects/:
#   - every UTF-16 unit that is not an ASCII letter or digit becomes `-`, so `é`
#     gives one `-` and an emoji two;
#   - a name of more than 200 characters is cut to 200, and `-` and a hash of the
#     whole path follow.
# It does not start in a directory whose name is not valid UTF-8, so there is no
# folder to name for one, and the two versions may differ there.

# transcript_projects_dir — the folder that holds one folder per project.
# CLAUDE_PROJECTS_DIR names it directly; CLAUDE_CONFIG_DIR is Claude Code's own.
transcript_projects_dir() {
    local config="${CLAUDE_CONFIG_DIR:-${HOME:-}/.claude}"
    command printf '%s\n' "${CLAUDE_PROJECTS_DIR:-$config/projects}"
}

# transcript_dir <absolute-path> — the folder of the sessions started there. Fails,
# and prints nothing on stdout, when the name cannot be computed: an empty name
# would send the caller to the folder of all projects.
transcript_dir() {
    # In the C locale a range holds ASCII only, and a length counts bytes.
    local LC_ALL=C
    local path="$1" name=""
    case "$path" in
        /*) ;;
        *)
            command echo "transcript-dir: not an absolute path: '$path'" >&2
            return 1
            ;;
    esac
    # Nearly every path is short printable ASCII, and needs no other program.
    if [ "${#path}" -gt 200 ] || [[ "$path" == *[!\ -~]* ]]; then
        name="$(_transcript_long_name "$path")"
    else
        name="${path//[!a-zA-Z0-9]/-}"
    fi
    if [ -z "$name" ]; then
        command echo "transcript-dir: cannot name the folder of '$path' (are od and awk on PATH?)" >&2
        return 1
    fi
    command printf '%s/%s\n' "$(transcript_projects_dir)" "$name"
}

# The whole rule. The hash is JavaScript's usual one, h = h * 31 + unit in 32 bits,
# without its sign and in base 36.
_transcript_long_name() {
    command printf '%s' "$1" | command od -An -v -tu1 | command awk '
        function unit(u) {
            hash = (hash * 31 + u) % 4294967296
            alnum = (u >= 48 && u <= 57) || (u >= 65 && u <= 90) || (u >= 97 && u <= 122)
            name = name (alnum ? sprintf("%c", u) : "-")
        }
        function done_char() {
            if (code >= 65536) {
                unit(55296 + int((code - 65536) / 1024))
                unit(56320 + (code - 65536) % 1024)
            } else {
                unit(code)
            }
        }
        {
            for (i = 1; i <= NF; i++) {
                byte = $i + 0
                if (left > 0) {
                    code = code * 64 + byte - 128
                    left--
                } else if (byte < 128) {
                    code = byte
                } else if (byte < 224) {
                    code = byte - 192
                    left = 1
                } else if (byte < 240) {
                    code = byte - 224
                    left = 2
                } else {
                    code = byte - 240
                    left = 3
                }
                if (left == 0) done_char()
            }
        }
        END {
            if (length(name) > 200) {
                if (hash >= 2147483648) hash = 4294967296 - hash
                digits = "0123456789abcdefghijklmnopqrstuvwxyz"
                do {
                    tail = substr(digits, hash % 36 + 1, 1) tail
                    hash = int(hash / 36)
                } while (hash > 0)
                name = substr(name, 1, 200) "-" tail
            }
            print name
        }'
}

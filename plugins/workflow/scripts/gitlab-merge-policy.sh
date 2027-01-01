# shellcheck shell=bash
# gitlab-merge-policy — must a human merge this GitLab MR? (#1898)
# Sourced by merge-when-green.sh, after gitlab-batch.sh.
#
# merge-policy.sh (#1387) answers that from a clone. A batch has none, so this file asks
# the GitLab API for the same facts and lets merge-policy.sh match them. All of it is
# read at the tip of the MR's target branch, never from the MR:
#
#   1. the target's tip, and librarian.toml there. Without human_merge_paths it stops
#      here: three reads, or two without the file.
#   2. what the MR changes: its diff version for the pinned sha.
#   3. what the merge changes: GitLab's trial merge of that sha into that tip, compared
#      with the tip. It finds a file that the target moved since.
#
# One difference from merge-policy.sh: GitLab compares an MR with one merge base, and a
# head can have several. Step 3 still covers everything that would land.
#
# The trial merge is `merge_ref`. Reading it can make GitLab refresh its own
# refs/merge-requests/<iid>/merge. It changes neither the MR nor the target branch.
#
# bash-3.2 clean, BSD-clean, coreutils via `command`.

GM_PY="$WL_DIR/gitlab-merge-paths.py"

gm_py() { python3 -I "$GM_PY" "$@"; }

# gm_get KEY ARGS… — run the parser and print its KEY. Any failure is exit 3.
gm_get() {
    local key="$1" ans
    shift
    ans="$(gm_py "$@")" || exit 3
    wl_val "$key" "$ans" || wl_die_tool "the parser printed no $key: $ans"
}

# gm_unknown I WHY — nobody can tell, so this MR is left for a human. Reading it again
# would not help.
gm_unknown() { gb_set "$1" skipped-blocked "detail=human-merge-unknown:$2"; }

# gm_shown ANSWER — the path= values of merge-policy.sh's answer as one token. They are
# shell-quoted; a space or a comma in one becomes an octal escape as well, because a
# batch line is split at spaces and this list at commas.
gm_shown() {
    local line out=""
    while IFS= read -r line; do
        case "$line" in path=*) line="${line#path=}" ;; *) continue ;; esac
        line="${line//\\ /\\040}"
        line="${line// /\\040}"
        line="${line//\\,/\\054}"
        line="${line//,/\\054}"
        out="$out${out:+,}$line"
    done <<EOT
$1
EOT
    command printf '%s' "$out"
}

# policy_mr I TARGET — check a green, mergeable MR against the human_merge_paths of
# TARGET, its url-encoded target branch, and record a state when it must not be merged
# now. Returns 1 when it may be.
policy_mr() {
    local i="$1" ep="projects/${GB_ENC[$1]}" sha="${GB_SHA[$1]}" d="$WL_WORK/policy.$1"
    local mr tip chain config version trial ans rc=0
    mr="$ep/merge_requests/${GB_MR[$i]}"

    gb_get "$ep/repository/branches/$2" "$d.branch.json"
    tip="$(gm_get commit branch "$d.branch.json")" || exit 3
    chain="$(gb_chain "policy.$i.tree" "$ep/repository/tree?ref=$tip")" || exit 3
    config="$(gm_get config config --page-size "$GB_PAGE_SIZE" --max-pages "$GB_MAX_PAGES" --chain "$chain")" || exit 3
    case "$config" in
        absent) return 1 ;;
        file) ;;
        *)
            gm_unknown "$i" "librarian.toml-$config"
            return 0
            ;;
    esac
    gb_get "$ep/repository/files/librarian.toml/raw?ref=$tip" "$d.toml"
    ans="$("$WL_DIR/merge-policy.sh" patterns --toml "$d.toml" 3>&-)" || rc=$?
    if [ "$rc" -eq 4 ]; then
        # It said why on stderr; this says for which MR.
        command printf '%s: that is about %s!%s\n' "$WL_NAME" "${GB_PROJ[$i]}" "${GB_MR[$i]}" >&2
        gm_unknown "$i" librarian.toml-unusable
        return 0
    fi
    [ "$rc" -eq 0 ] && ans="$(wl_val patterns "$ans")" || wl_die_tool "merge-policy.sh patterns failed (exit $rc)"
    [ "$ans" != 0 ] || return 1

    chain="$(gb_chain "policy.$i.versions" "$mr/versions")" || exit 3
    version="$(gm_get version version --sha "$sha" --page-size "$GB_PAGE_SIZE" --max-pages "$GB_MAX_PAGES" --chain "$chain")" || exit 3
    if [ "$version" = - ]; then
        gb_set "$i" waiting "detail=human-merge-check:no-diff-for-this-sha-yet"
        return 0
    fi
    gb_get "$mr/versions/$version" "$d.version.json"
    if ! gb_get "$mr/merge_ref" "$d.trial.json" 400; then
        # No trial merge right now: the MR stopped being mergeable, or another check of it
        # is running. Ask again at the next poll. One that lasts waits until the time limit,
        # with GitLab's reason on stderr.
        gb_set "$i" waiting "detail=human-merge-check:no-trial-merge"
        return 0
    fi
    trial="$(gm_get commit trial "$d.trial.json")" || exit 3
    gb_get "$ep/repository/commits/$trial" "$d.commit.json"
    ans="$(gm_get tied tied --target "$tip" --sha "$sha" --commit "$trial" "$d.commit.json")" || exit 3
    if [ "$ans" != 1 ]; then
        # The target moved since its tip was read, or GitLab's trial merge is older.
        gb_set "$i" waiting "detail=human-merge-check:target-moved"
        return 0
    fi
    gb_get "$ep/repository/compare?from=$tip&to=$trial&straight=true" "$d.compare.json"

    ans="$(gm_py paths --sha "$sha" --version "$d.version.json" --compare "$d.compare.json" --out "$d.paths")" || exit 3
    case "$ans" in
        unknown=?*)
            gm_unknown "$i" "${ans#unknown=}"
            return 0
            ;;
        paths=?*) ;;
        *) wl_die_tool "the parser printed no paths: $ans" ;;
    esac
    ans="$("$WL_DIR/merge-policy.sh" match --toml "$d.toml" --paths "$d.paths" 3>&-)" || rc=$?
    case "$rc:$(wl_val human_merge "$ans" || true)" in
        0:false) return 1 ;;
        1:true) gb_set "$i" human-merge "matched=$(wl_val matched "$ans" || true) paths=$(gm_shown "$ans")" ;;
        4:*) gm_unknown "$i" cannot-match ;;
        *) wl_die_tool "merge-policy.sh match failed (exit $rc): $ans" ;;
    esac
}

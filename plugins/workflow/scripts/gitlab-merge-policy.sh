# shellcheck shell=bash
# gitlab-merge-policy — may this GitLab MR be merged here? (#1898, #1931)
# Sourced by merge-when-green.sh, after gitlab-batch.sh.
#
# Must a human merge it (review.human_merge_paths), and would it close an issue where that
# is forbidden (merge.closing_keywords)? merge-policy.sh (#1387) and closing-keywords.sh
# (#1911) answer that from a clone. A batch has none, so this file asks the GitLab API for
# the same facts and lets those two match them. Both settings are read at the tip of the
# MR's target branch, never from the MR:
#
#   1. the target's tip, and librarian.toml there. With neither setting it stops
#      here: three reads, or two without the file.
#
# For human_merge_paths:
#   2. what the MR changes: its diff version for the pinned sha.
#   3. what the merge changes: GitLab's trial merge of that sha into that tip, compared
#      with the tip. It finds a file that the target moved since.
#
# For closing_keywords = "forbid":
#   4. the commits from that tip to the pinned sha, and the issues that GitLab says the MR
#      closes. The title and the description are in the MR as last read.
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

# policy_mr I TARGET — check a green, mergeable MR against the settings of TARGET, its
# url-encoded target branch, and record a state when it must not be merged now. Returns 1
# when it may be.
policy_mr() {
    local i="$1" ep="projects/${GB_ENC[$1]}" sha="${GB_SHA[$1]}" d="$WL_WORK/policy.$1"
    local mr tip chain config closing ans rc=0
    mr="$ep/merge_requests/${GB_MR[$i]}"
    command rm -f "$d.text"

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
    closing="$("$WL_DIR/closing-keywords.sh" policy --toml "$d.toml" 3>&-)" &&
        closing="$(wl_val policy "$closing")" || wl_die_tool "closing-keywords.sh policy failed"
    [ "$ans" = 0 ] || ! reserved_mr || return 0
    case "$closing" in
        allow | unset) return 1 ;;
        forbid) closing_mr ;;
        *) wl_die_tool "closing-keywords.sh printed an unknown policy: $closing" ;;
    esac
}

# reserved_mr — policy_mr's part for human_merge_paths. Reads its variables, and returns as
# it does.
reserved_mr() {
    local chain version trial ans rc=0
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

# closing_mr — policy_mr's part for closing_keywords = "forbid". Reads its variables, and
# returns as it does.
closing_mr() {
    local commits issues doc="$WL_WORK/mr.$i.json" ans found line ref n=0 shown="" rc=0
    commits="$(gb_chain "policy.$i.commits" "$ep/repository/commits?ref_name=$tip..$sha")" || exit 3
    issues="$(gb_chain "policy.$i.issues" "$mr/closes_issues")" || exit 3
    ans="$(gm_py closing --sha "$sha" --mr "$doc" --commits "$commits" --issues "$issues" \
        --page-size "$GB_PAGE_SIZE" --max-pages "$GB_MAX_PAGES" --out "$d.texts")" || exit 3
    if [ "$(wl_val commits "$ans" || true)" = - ]; then
        # The MR was merged meanwhile, or GitLab does not know the range.
        gb_set "$i" waiting "detail=closing-check:no-commits-for-this-sha"
        return 0
    fi
    issues="$(wl_val issues "$ans")" || wl_die_tool "the parser printed no issues: $ans"
    found="$("$WL_DIR/closing-keywords.sh" match --texts "$d.texts" 3>&-)" || rc=$?
    case "$rc:$(wl_val closing "$found" || true)" in
        0:none | 1:found) ;;
        *) wl_die_tool "closing-keywords.sh match failed (exit $rc): $found" ;;
    esac
    if [ "$issues" != - ]; then
        for ref in ${issues//,/ }; do found="$found"$'\n'"hit=forge: $ref"; done
    fi
    while IFS= read -r line; do
        case "$line" in hit=*) line="${line#hit=}" ;; *) continue ;; esac
        command printf '%s: %s!%s would close an issue: %s\n' "$WL_NAME" "${GB_PROJ[$i]}" "${GB_MR[$i]}" "$line" >&2
        n=$((n + 1))
        [ "$n" -le 20 ] || continue
        # `commit SHA: TEXT` is shown as commit:SHA, and `forge: #N` as forge:#N.
        case "$line" in forge:*) ;; *) line="${line%%: *}" ;; esac
        line="${line/: /:}"
        shown="$shown${shown:+,}${line/ /:}"
    done <<EOT
$found
EOT
    if [ "$n" -gt 0 ]; then
        gb_set "$i" skipped-blocked "detail=closes-issue matched=$n in=$shown"
        return 0
    fi
    # Something was found, and the loop above saw none of it.
    [ "$rc:$issues" = 0:- ] || wl_die_tool "lost what closes an issue: $found"
    # For text_changed.
    gm_get text text "$doc" >"$d.text" || exit 3
    return 1
}

# text_changed I — was the MR's title or description edited since closing_mr read them?
# Always "no" where closing keywords are allowed.
text_changed() {
    local now
    [ -e "$WL_WORK/policy.$1.text" ] || return 1
    now="$(gm_get text text "$WL_WORK/mr.$1.json")" || exit 3
    [ "$now" != "$(command cat "$WL_WORK/policy.$1.text")" ]
}

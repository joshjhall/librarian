#!/usr/bin/env bash
# wait-merged-batch — bounded wait for the POST-MERGE pipelines of a batch of
# GitLab merges, with their deploy jobs, in one call (#1434, part of #1246).
#
# Run it after merge-when-green.sh, on the file its --merged-out wrote.
# wait-merged.sh answers the same question for one commit of this checkout.
#
# Usage:
#   wait-merged-batch.sh --file FILE --level L
#       [--deploy-stage NAME] [--deploy-job NAME]... [--require-deploy]
#       [--elapsed-min N] [--extensions-used K] [--interval S]
#
#   --file            one merge per line: `project merge_sha`. A blank, malformed
#                     or duplicate line refuses the whole file (exit 2).
#   --deploy-stage    the CI stage whose jobs are deploys (default `deploy`).
#   --deploy-job      also count this job, by exact name; repeatable. Named
#                     because GitLab's job list does not say which jobs deploy.
#                     A name no job has is listed `name:absent`, and turns an
#                     otherwise successful deploy into deploy=none.
#   --require-deploy  `passed` needs deploy=success. Without it a manual, skipped
#                     or absent deploy is reported but does not fail the merge.
#
# What counts: EVERY pipeline for the sha on the project's default branch, until
# all of them have settled. No pipeline yet is waiting, never passed. So a merge
# into another branch, or a project without CI, waits to the ceiling. States:
#   passed   every pipeline green, and no deploy job failed or is unfinished. A
#            pipeline stopped at a manual job counts as green once its deploy
#            has succeeded or is that manual job
#   failed   a pipeline or a deploy job failed or was canceled — including a
#            deploy job with allow_failure, which leaves its pipeline green —
#            or every pipeline was skipped, so no CI ran (pipelines-skipped),
#            or --require-deploy was given and every pipeline is green, but the
#            deploy is manual, skipped or none (deploy-required)
#   waiting  anything else
# A later merge can auto-cancel an earlier merge's pipeline on the same branch.
# That earlier merge is `failed` (`…:canceled`): its own pipeline never finished.
# Deploys run by a downstream (triggered) pipeline are not seen: deploy=none.
#
# GitLab only. The host is glab's own choice: GITLAB_HOST, else the host of the git
# checkout this runs in, else gitlab.com. The batch file names no host, so set
# GITLAB_HOST when running from another project's checkout.
#
# Stdout: one line per state change, as it happens —
#     project=g/p sha=<sha> state=passed deploy=manual pipelines=11:success
#         jobs=deploy-prod:manual           (one line, wrapped here)
#   then wait-loop.sh's level-mode block (absent on exit 3), then always
#     summary=batch total=N waiting=N passed=N failed=N
#
# Exit codes: 0 every merge passed   1 every merge settled, at least one failed
#   2 usage, or a refused batch file   3 tool error, NEVER pending
#   8 checkpoint (L1-L2)   9 merges still waiting at the ceiling
#
# bash-3.2 clean, BSD-clean, coreutils via `command`; python3 >= 3.11.
set -euo pipefail
# bash 3.2: without this, a failed `command x || ...` ends the script (#1950).
[ "${BASH_VERSINFO[0]}" -ge 5 ] || command() { if [[ " cd echo printf read " == *" ${1-} "* ]]; then builtin "$@"; else (builtin command "$@"); fi; }

WL_DIR="$(cd "$(command dirname "${BASH_SOURCE[0]}")" && pwd)"
WL_NAME="wait-merged-batch"
WL_USAGE="Usage: wait-merged-batch.sh --file FILE --level L
         [--deploy-stage NAME] [--deploy-job NAME]... [--require-deploy]
         [--elapsed-min N] [--extensions-used K] [--interval S]
FILE holds one merge per line: project merge_sha
env: LIBRARIAN_WAIT_PROBE_TIMEOUT, LIBRARIAN_CI_WAIT_GITLAB_PAGE_SIZE,
     LIBRARIAN_CI_WAIT_GITLAB_MAX_PAGES, LIBRARIAN_CI_WAIT_TIMEOUT,
     LIBRARIAN_CI_WAIT_MAX_EXTENSIONS"
# shellcheck source=./wait-loop.sh
. "$WL_DIR/wait-loop.sh"
# shellcheck source=./gitlab-batch.sh
. "$WL_DIR/gitlab-batch.sh"

# shellcheck disable=SC2034  # read by gitlab-batch.sh
GB_STATES="waiting passed failed"
deploy_args=(--stage deploy)
require_deploy=0

while [ "$#" -gt 0 ]; do
    case "$1" in
        --file | --level | --deploy-stage | --deploy-job | --elapsed-min | --extensions-used | --interval)
            [ "$#" -ge 2 ] || wl_die_usage "$1 needs a value"
            # An explicitly passed but EMPTY value is a failed substitution.
            [ -n "$2" ] || wl_die_usage "$1 was given an empty value"
            case "$1" in
                # The parser takes the last --stage, so this overrides the default.
                --deploy-stage) deploy_args+=(--stage "$2") ;;
                --deploy-job) deploy_args+=(--job "$2") ;;
                *) gb_flag "$1" "$2" ;;
            esac
            shift 2
            ;;
        --require-deploy)
            require_deploy=1
            shift
            ;;
        -h | --help)
            command printf '%s\n' "$WL_USAGE"
            exit 0
            ;;
        *) wl_die_usage "unknown argument '$1'" ;;
    esac
done

gb_load sha

gb_label() {
    command printf 'project=%s sha=%s' "${GB_PROJ[$1]}" "${GB_SHA[$1]}"
}

# step_merge I — one poll of one merge.
step_merge() {
    local i="$1" ep branch chain polled result ids id pairs deploy state=failed chains=()
    ep="projects/${GB_ENC[$i]}"
    branch="$(gb_default_branch "$i")" || exit 3
    chain="$(gb_chain main "$ep/pipelines?sha=${GB_SHA[$i]}&ref=$branch")" || exit 3
    polled="$(gb_py settled --sha "${GB_SHA[$i]}" --page-size "$GB_PAGE_SIZE" \
        --max-pages "$GB_MAX_PAGES" --chain "$chain")" || exit 3
    result="$(wl_val result "$polled")" || wl_die_tool "the parser printed no result"
    pairs="pipelines=$(wl_val summary "$polled" || true)"
    if [ "$result" = pending ]; then
        gb_set "$i" waiting "$pairs"
        return 0
    fi
    if [ "$result" = skipped ]; then
        gb_set "$i" failed "$pairs detail=pipelines-skipped"
        return 0
    fi

    ids="$(wl_val ids "$polled" || true)"
    for id in ${ids//,/ }; do
        chain="$(gb_chain "jobs.$id" "$ep/pipelines/$id/jobs")" || exit 3
        chains+=(--chain "$chain")
    done
    polled="$(gb_py deploy "${deploy_args[@]}" --page-size "$GB_PAGE_SIZE" \
        --max-pages "$GB_MAX_PAGES" ${chains[@]+"${chains[@]}"})" || exit 3
    deploy="$(wl_val deploy "$polled")" || wl_die_tool "the parser printed no deploy state"
    pairs="deploy=$deploy $pairs jobs=$(wl_val jobs "$polled" || true)"
    # Stopped at a manual job: settled only if that job is the deploy, or the
    # deploy has already ended. Any other gate still has the deploy to come.
    if [ "$result" = manual ]; then
        case "$deploy" in
            manual | success) result=pass ;;
            failed) ;;
            *) state=waiting ;;
        esac
    fi
    if [ "$result" = pass ]; then
        case "$deploy" in
            success) state=passed ;;
            running) state=waiting ;;
            failed) ;;
            *)
                if [ "$require_deploy" = 1 ]; then
                    pairs="$pairs detail=deploy-required"
                else
                    state=passed
                fi
                ;;
        esac
    fi
    gb_set "$i" "$state" "$pairs"
}

# probe — one poll of the batch, for wl_main. Runs inside `$(probe) || exit 3`
# where set -e is OFF, so every step that can fail carries its own exit.
probe() {
    local i=0
    while [ "$i" -lt "$GB_N" ]; do
        [ "$(gb_state "$i")" != waiting ] || step_merge "$i"
        i=$((i + 1))
    done
    gb_result passed
}

gb_run

# shellcheck shell=bash
# Hook-entry and CI-config rules for check-repo-baseline: the bash twin of
# ci_hook_rules.py, which documents each rule. Sourced by patterns.sh; it reads
# that file's globals and calls its emit, clean, raw, runs, section and expand.
#
# Keep the two in step rule by rule: the fixture suites compare their bytes. The
# awk is POSIX: no {n} intervals, no gensub, no arrays from match().
#
# shellcheck disable=SC2154 # patterns.sh sets the globals

SECURITY_RX='gitleaks|trufflehog|detect-secrets|git-secrets|trivy|grype|semgrep|codeql|osv-scanner|snyk|bandit|pip-audit|govulncheck|dependency-review|sast|cargo[ -](audit|deny)|(npm|pnpm|yarn) +audit|[Ss]ecurity|secret[-_ ]?(scan|detection)[a-z]*|[SD]AST|dast|Secret-Detection|(dependency|Dependency|container|Container)-[Ss]canning'

flatten() { # stdin YAML -> `Y<TAB>line<TAB>a/b/0/c<TAB>value`
    command awk '
        function unquote(s,    q) {
            q = substr(s, 1, 1)
            if (length(s) < 2 || (q != "\"" && q != "\047") || substr(s, length(s)) != q) return s
            s = substr(s, 2, length(s) - 2)
            if (q == "\"") gsub(/\\"/, "\"", s)
            return s
        }
        # Leave the deeper entries; at the same indent a list item always ends, and
        # a key does unless a dash follows it (a list may sit at its key`s indent).
        function pop(indent, items_only) {
            while (top && (at[top] > indent || (at[top] == indent && (item[top] || !items_only)))) top--
            return top ? path[top] "/" : ""
        }
        function push(indent, is_item) { at[++top] = indent; item[top] = is_item; path[top] = last }
        # A line that ends in a backslash, or that YAML folds, takes the next one in.
        # 64 is MAX_JOINED.
        function show(text, fold, plain) {
            if (held != "" && last == held_at && held_text != "" && (fold || held_text ~ /\\$/) && joined < 64) {
                sub(/ *\\$/, "", held_text)
                held_text = held_text " " text
                held_text = substr(plain ? unquote(held_text) : held_text, 1, 2000)
                joined++
                return
            }
            flush()
            held = "Y\t" NR "\t" last "\t"
            held_at = last
            held_text = plain ? unquote(text) : text
            joined = 0
        }
        function flush() { if (held != "") print held held_text }
        BEGIN {
            block = -1
            key_rx = "^(\"[^\"]*\"|\047[^\047]*\047|[^]\"\047{}[,:&*!|>%@`]([^:]|:+[^ :])*):( |$)"
        }
        {
            $0 = substr($0, 1, 2000) # MAX_LINE; 500 below is MAX_PATH
            gsub(/\t/, " ")
            sub(/ +$/, "")
            text = $0
            sub(/^ +/, "", text)
            if (text == "") { gap = 1; next }
            near = !gap
            gap = 0
            indent = length($0) - length(text)
            if (block >= 0 && indent > block) {
                if (base < 0) base = indent
                fold = (folds && near && level && indent == base)
                level = (indent == base)
                show(text, fold, 0)
                next
            }
            block = -1
            if (text == "---") next
            fresh = 0
            dashes = 0
            while (dashes < 16 && match(text, /^-( +|$)/)) { # MAX_DASHES
                dashes++
                size = RLENGTH
                parent = pop(indent, 1)
                last = substr(parent (count[parent]++ + 0), 1, 500)
                push(indent, 1)
                holder = indent
                indent += size
                text = substr(text, size + 1)
                fresh = 1
            }
            if (match(text, key_rx)) {
                key = substr(text, 1, RLENGTH)
                text = substr(text, RLENGTH + 1)
                sub(/: ?$/, "", key)
                sub(/ +$/, "", key)
                key = unquote(key)
                gsub(/\//, "_", key)
                key = substr(key, 1, 200) # MAX_KEY
                last = substr(pop(indent, 0) key, 1, 500)
                push(indent, 0)
                sub(/^ +/, "", text)
                holder = indent
                fresh = 1
            }
            sub(/^&[A-Za-z0-9_-]+ */, "", text)
            if (fresh && text ~ /^[|>][-+0-9]*$/) {
                block = holder
                base = -1
                folds = (text ~ /^>/)
                level = 0
                text = ""
            }
            show(text, near && !fresh, 1)
        }
        END { flush() }'
}

# Shared by the awk programs below. `row` splits a `Y` line; its value may hold
# anything but a tab. `some` renders `line 3` or `lines 3, 9, ...`, five at most.
RULES_AWK='
    function row() { number = $2; where = $3; value = $4 }
    function add(list, n) {
        size[list]++
        if (size[list] <= 5) nums[list] = nums[list] (size[list] > 1 ? ", " : "") n
    }
    function some(list) {
        return (size[list] == 1 ? "line " : "lines ") nums[list] (size[list] > 5 ? ", ..." : "")
    }
    # LINE with each printed message gone, up to the next command or the end of its $(...).
    function unsaid(line) {
        gsub(/(^|[^A-Za-z0-9_-])(echo|printf) ([$][(][^()]*[)]|[^;&|()"\047]|"[^"]*"|\047[^\047]*\047)*(["\047][^;&|()]*)?/, " ", line)
        return line
    }
    function out(file, category, evidence) { print file "\t" category "\t" evidence "\tMEDIUM" }
'

scan_entries() { # one line per finding: file, category, evidence, certainty
    {
        printf '%s\n' "$checked" | command awk -F '\t' '{ print "T\t" $1 "\t" $2 "\t" $8 "\t" $9 }'
        printf '%s\n' "$TRACKED" | command sed "s/^/F$TAB/"
        printf '%s\n' "$HOOKS" | flatten
    } | HOOK_FILE="$HOOK_FILE" command awk -F '\t' "$RULES_AWK"'
        function invokes(line, rx) {
            line = unsaid(line)
            gsub(/(^|[ ;&|({!])(just|make|command +-v|which|type|hash)( +-[^ ;&|]*)* +[^ ;&|]+/, " ", line)
            return line ~ ("(^|[ ;&|({])(" rx ")([@ ;&|)]|$)")
        }
        # LINE with no runner that finds or fetches the tool: the host need not have it.
        # The flags named here take the next word as their value.
        function unfetched(line) {
            gsub(/(^|[ ;&|({!])(uvx|npx|bunx|pipx run|uv run|poetry run)( +(-[pwcCP]|--(from|with|with-editable|with-requirements|package|python|spec|pip-args|extra|group|only-group|directory|project|env-file|index|default-index|index-url|workspace)) +[^- ;&|][^ ;&|]*| +-[^ ;&|]*)* +[^ ;&|]+/, " ", line)
            return line
        }
        function setting(text) { na++; aline[na] = number; aowner[na] = owner; akey[na] = key; aval[na] = substr(text, 1, 1000) # MAX_SETTING
            sets[owner, key] = 1
            if ((key == "skip" || key == "only") && guards(aval[na])) sets[owner, "guard"] = 1
            if (key == "stage_fixed" && aval[na] == "true") sets[owner, "restage"] = 1
        }
        # The stage, each level under it and the entry itself may hold a setting.
        function inherits(path, what,    n, i, part, owner) {
            n = split(path, part, "/")
            for (i = 1; i <= n; i++) {
                owner = (i > 1 ? owner "/" : "") part[i]
                if ((owner, what) in sets) return 1
            }
            return 0
        }
        function guards(text) { return unsaid(text) ~ /(^|[^A-Za-z0-9_-])(command +-v|which|type|hash) | (--)?version([ ;&|)>]|$)/ }
        # LINE with no redirect, and each quoted text that holds a separator or a
        # parenthesis made one word. One that runs a rewrite RX is a command, and stays.
        function unquoted(line, rx,    done, mark, text, size, piece) {
            # Read left to right in one pattern, so that no piece can cut into another: an
            # escaped character, a redirect, a quoted text. Comments are gone.
            while (match(line, /\\.|[0-9&]?>(&[0-9]| *(\\.|"([^"\\]|\\.)*"|\047[^\047]*\047|[^ ;&|()`"\047\\])+)|"([^"\\]|\\.)*"|\047[^\047]*\047/)) {
                size = RLENGTH
                mark = substr(line, RSTART, 1)
                text = substr(line, RSTART + 1, size - 2)
                done = done substr(line, 1, RSTART - 1)
                piece = substr(line, RSTART, size)
                # An escaped separator parts nothing.
                if (mark == "\\") done = done (piece ~ /[;&|()]/ ? "x" : piece)
                line = substr(line, RSTART + size)
                if (mark !~ /["\047]/) continue
                if (text !~ /[;&|()]/) { done = done mark text mark; continue }
                # The inner shell reads each escaped quote as a plain one.
                if (mark == "\"") gsub(/\\"/, "\"", text)
                if (rewrites(text, rx, 1)) done = done mark unquoted(text, rx) mark
                else done = done "x"
            }
            return done line
        }
        # LINE holds a command that rewrites files: a check beside it does not excuse it.
        # With ANY, neither does its own --check.
        function rewrites(line, rx, any,    n, i, part) {
            line = unsaid(line)
            # Quoted text goes first, so a quoted paren cannot hide a $(...). The words with
            # no space lead: they may sit in a $(...) that is itself quoted. An escaped quote
            # is hidden from that step, since it neither opens nor ends a word.
            gsub(/\\"/, "\001", line)
            gsub(/\\\047/, "\002", line)
            gsub(/"[^" ]*[;&|][^" ]*"|\047[^\047 ]*[;&|][^\047 ]*\047/, "x", line)
            gsub(/\001/, "\\\"", line)
            gsub(/\002/, "\\\047", line)
            line = unquoted(line, rx)
            # A $(...) moves to the end, as commands of its own.
            while (match(line, /[$][(][^()]*[)]|`[^`]*`/))
                line = substr(line, 1, RSTART - 1) "x" substr(line, RSTART + RLENGTH) ";" substr(line, RSTART + 1, RLENGTH - 2)
            n = split(line, part, /[;&|]+/)
            for (i = 1; i <= n; i++)
                if (part[i] ~ rx && (any || part[i] !~ /--(check|diff|dry-run)([ =;&|)]|$)/)) return 1
            return 0
        }
        function entry(path) {
            if (!(path in seen)) { seen[path] = 1; entries[++ne] = path }
        }
        function note(list, tool) {
            if ((list, tool) in noted) return
            noted[list, tool] = 1
            names[list] = names[list] (names[list] == "" ? "" : ", ") tool
        }
        # Something the repo cannot work without: git, the shell, its own compiler.
        function core_part(name) {
            if (name == "git" || name == "sh" || name == "bash") return 1
            return (name == "cargo" && ("Cargo.toml" in tracked)) ||
                (name == "go" && ("go.mod" in tracked)) ||
                (name == "swift" && ("Package.swift" in tracked))
        }
        function needless(text,    rest, name) {
            rest = text
            while (match(rest, /(^|[^A-Za-z0-9_-])(command +-v|which|type|hash) +["\047]?[A-Za-z0-9_.\/-]+/)) {
                name = substr(rest, RSTART, RLENGTH)
                rest = substr(rest, RSTART + RLENGTH)
                sub(/.*[ "\047]/, "", name)
                if (core_part(name)) return 1
            }
            rest = text
            # A script whose presence is tested; one that is run instead decides by itself.
            while (match(rest, /((^|[ ;&|(!])(test|\[\[?) +(! +)?-[efrsx]|(^|[^A-Za-z0-9_-])(command +-v|which|type|hash)) +["\047]?[A-Za-z0-9_.\/-]+[.](sh|bash|py|js|mjs)([^A-Za-z0-9_.\/-]|$)/)) {
                name = substr(rest, RSTART, RLENGTH)
                rest = substr(rest, RSTART + RLENGTH)
                # Give back the character that ended the name: it may start the next test.
                if (name ~ /[^A-Za-z0-9_.\/-]$/) {
                    rest = substr(name, length(name)) rest
                    name = substr(name, 1, length(name) - 1)
                }
                sub(/.*[ "\047]/, "", name)
                sub(/^[.]\//, "", name)
                if (name in tracked) return 1
            }
            return 0
        }
        function guard_shape(key, text) {
            gsub(/[0-9&]?>(&[0-9]| *[^ ;&|]+)/, "", text)
            gsub(/^ +| +$/, "", text)
            if (key == "skip") return text ~ /^(command +-v|which|type|hash) +[^;&|]*$/
            return text ~ /^! *(command +-v|which|type|hash) +[^;&|]*$/
        }
        function report(list, category, before, after) {
            if (names[list] != "") out(target, category, before names[list] after " [core.md section 1]")
        }
        BEGIN { target = ENVIRON["HOOK_FILE"] }
        $1 == "T" { tool[++nt] = $2; rx[nt] = $3; staged[nt] = ($4 == "staged"); fix[nt] = $5; next }
        $1 == "F" { tracked[$2] = 1; next }
        # An entry may be named `glob` or `run`; a mark keeps its name from reading as one.
        { row(); sub(/^[a-z-]+\/(commands|scripts)\//, "&=", where) }
        match(where, /\/(skip|only|glob|files|file_types|stage_fixed)(\/|$)/) {
            owner = substr(where, 1, RSTART - 1)
            key = substr(where, RSTART + 1, RLENGTH - 1)
            rest = substr(where, RSTART + RLENGTH)
            sub(/\/$/, "", key)
            text = value
            if (key != "skip" && key != "only") { if (!index(rest, "/")) setting(text) } # `glob: package.json` arrives empty
            else if (where ~ /\/run$/) setting(text)
            else { # a flow map or list, one `run:` or more
                count = split(value, parts, "run:")
                for (i = 2; i <= count; i++) {
                    sub(/^[ "\047]*/, "", parts[i])
                    sub(/["\047}{ ,\]]*$/, "", parts[i])
                    setting(parts[i])
                }
            }
        }
        where ~ /\/(skip|only)(\/|$)/ || where !~ /^(pre-commit|commit-msg|pre-push)\// { next }
        where ~ /\/(run|script)$/ {
            path = where
            sub(/\/(run|script)$/, "", path)
            entry(path)
            if (where ~ /\/run$/) { nr++; rval[nr] = value; if (!(path in head)) head[path] = nr; else after[tail[path]] = nr; tail[path] = nr }
            next
        }
        match(where, /^[a-z-]+\/scripts\/[^\/]+/) { entry(substr(where, 1, RLENGTH)) }
        END {
            for (e = 1; e <= ne; e++) {
                path = entries[e]
                own_list = cached = files = 0
                guarded = inherits(path, "guard")
                restage = inherits(path, "restage")
                for (i = head[path]; i; i = after[i]) {
                    if (guards(rval[i])) guarded = 1
                    if (rval[i] ~ /--(cached|staged)/) cached = own_list = 1
                    if (index(rval[i], "{staged_files}")) own_list = 1
                    if (index(rval[i], "{files}") && inherits(path, "files")) files = 1
                    if (index(rval[i], "git add")) restage = 1
                }
                for (t = 1; t <= nt; t++) {
                    used = fixes = on_host = 0
                    for (i = head[path]; i; i = after[i]) {
                        if (!invokes(rval[i], rx[t])) continue
                        used = 1
                        if (invokes(unfetched(rval[i]), rx[t])) on_host = 1
                        if (fix[t] != "-" && rewrites(rval[i], fix[t])) fixes = 1
                    }
                    if (!used) continue
                    if (on_host && !guarded) note("unguarded", tool[t])
                    if (path !~ /^pre-commit/) continue
                    if (staged[t] && !(inherits(path, "glob") || inherits(path, "file_types") || files || cached)) note("unscoped", tool[t])
                    if (staged[t] && !(own_list || files)) note("whole", tool[t])
                    if (fixes && !restage) note("unstaged", tool[t])
                }
            }
            report("unguarded", "misguarded-hook-tool", "No skip guard for: ", ". A host without the tool cannot commit or push: skip the entry when it is absent")
            for (i = 1; i <= na; i++) {
                if (akey[i] != "skip" && akey[i] != "only") continue
                if (aowner[i] !~ /^(pre-commit|commit-msg|pre-push)(\/|$)/) continue
                if (guard_shape(akey[i], aval[i])) add("inverted", aline[i])
                if (needless(aval[i])) add("needless", aline[i])
            }
            if (size["inverted"]) out(target, "misguarded-hook-tool", "Inverted skip guard (" some("inverted") "): it skips the check when the tool is present [core.md section 1]")
            if (size["needless"]) out(target, "misguarded-hook-tool", "Skip guard for the build toolchain or an in-repo script (" some("needless") "): its absence must fail, not skip [core.md section 1]")
            report("unscoped", "unscoped-hook-command", "Pre-commit entry with no glob: for: ", "")
            report("whole", "unscoped-hook-command", "Pre-commit entry that does not pass {staged_files} to: ", "")
            report("unstaged", "unscoped-hook-command", "Pre-commit formatter with no stage_fixed: true for: ", "")
        }'
}

scan_stages() { # a tool that runs, but not at each hook stage it is listed for
    local tool pattern stages ref stage own n=0 names="" at="" gaps where
    local texts=() reached=()
    for stage in pre-commit commit-msg pre-push; do
        own="$(section "$HOOKS" "$stage")"
        [ -n "$own" ] || continue
        expand "$own"
        texts[n]="$own"
        reached[n]="$EXPANDED"
        names="$names $stage"
        n=$((n + 1))
    done
    while IFS="$TAB" read -r tool pattern _ _ _ stages ref _ _; do
        at=""
        n=0
        for stage in $names; do
            if runs "${texts[n]}" "${reached[n]}" "$pattern"; then at="$at $stage"; fi
            n=$((n + 1))
        done
        gaps=""
        for stage in ${stages//,/ }; do
            case "$names " in *" $stage "*) ;; *) continue ;; esac
            case "$at " in *" $stage "*) ;; *) gaps="$gaps or $stage" ;; esac
        done
        where="the hooks"
        [ -n "$at" ] || where=CI
        if [ -n "$gaps" ] && { [ -n "$at" ] || runs "$ci_own" "$ci_run" "$pattern"; }; then
            emit "$HOOK_FILE" "misplaced-hook-tool" \
                "$tool runs in $where but not at ${gaps# or }: add it there [$ref]" "$hook_shape_cert"
        fi
    done <<EOT
$checked
EOT
}

scan_versions() {
    local f
    {
        printf '%s\n' "$checked" | command awk -F '\t' '{ print "T\t" $1 "\t" $2 }'
        while IFS= read -r f; do
            # Tracked spelling only: a case-insensitive disk also has `Justfile`.
            case "$NL$TRACKED$NL" in *"$NL$f$NL"*) ;; *) continue ;; esac
            [ -n "$f" ] || continue
            clean "$f" | F="$f" command awk '{ gsub(/\t/, " "); print "L\t" ENVIRON["F"] "\t" NR "\t" substr($0, 1, 2000) }'
        done <<EOT
tools.versions
.tool-versions
mise.toml
.mise.toml
ruff.toml
.ruff.toml
$HOOK_FILE
$ci_files
$includes
$actions
justfile
Justfile
.justfile
$(listing just .just)
Makefile
makefile
GNUmakefile
EOT
    } | command awk -F '\t' "$RULES_AWK"'
        $1 == "T" {
            tool[++nt] = $2
            rx[nt] = "(^|[^a-z0-9])(" $3 ")[a-z_-]*[] =:@/\"\047]*v?[0-9]+[.][0-9]+[.][0-9]+"
            next
        }
        {
            line = tolower($4)
            for (t = 1; t <= nt; t++) {
                if (line !~ rx[t] && !(tool[t] == "ruff" && ($2 == "ruff.toml" || $2 == ".ruff.toml") &&
                    $4 ~ /^ *required-version *=.*[0-9]+[.][0-9]+/)) continue
                if (++hits[t] == 2) { file[t] = $2; second[t] = $3 }
            }
        }
        END {
            for (t = 1; t <= nt; t++) if (hits[t] > 1)
                out(file[t], "duplicated-tool-version", tool[t] " has a literal version on " hits[t] " lines (here: line " second[t] "): keep one pin and read it through one accessor [core.md section 4]")
        }'
}

scan_ci() {
    local kind list f
    for kind in github gitlab; do
        list="$workflows$NL$actions"
        [ "$kind" = github ] || list="$gitlab$NL$includes"
        while IFS= read -r f; do
            [ -n "$f" ] || continue
            printf '@\t%s\t%s\n' "$kind" "$f"
            raw "$f" | command awk '{ gsub(/\t/, " "); print "R\t" NR "\t" $0 }'
            clean "$f" | flatten
        done <<EOT
$list
EOT
    done | command awk -F '\t' "$RULES_AWK"'
        function pinned(image) {
            if (index(image, "$") || index(image, "@sha256:")) return 1
            sub(/.*\//, "", image)
            return image ~ /^[^:]*:.*([0-9][.][0-9]|[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9])/
        }
        function images(text,    n, i, list, loose) {
            loose = 0
            n = 1
            list[1] = text
            # Only a flow list is split: `${{ vars.X }}` has spaces of its own.
            if (text ~ /^\[/) n = split(text, list, "[][,\"\047 ]+")
            for (i = 1; i <= n; i++) if (list[i] != "" && !pinned(list[i])) loose = 1
            if (loose) add("floating", number)
        }
        function pins(    ref) {
            if (where ~ /(^|\/)uses$/ && !gitlab) {
                if (index(value, "docker://") == 1) images(substr(value, 10))
                else if (value != "" && index(value, "./") != 1 && !index(value, "$")) {
                    ref = value
                    if (!sub(/.*@/, "", ref)) ref = ""
                    if (length(ref) != 40 || ref !~ /^[0-9a-f]+$/) add("loose", number)
                    else if (raw[number] !~ /^[^#]*#.*([0-9]|branch|main|master|stable|nightly)/) add("silent", number)
                }
            } else if (gitlab ? (where ~ /^([^\/]+\/)?(image|image\/name|services|services\/[0-9]+|services\/[0-9]+\/name)$/ && where !~ /^variables\//) : where ~ /^jobs\/[^\/]+\/(container|container\/image|services\/[^\/]+\/image)$/) {
                if (index(value, "{") != 1) images(value)
            }
        }
        function full_depth(path, text) {
            if (path == "variables/GIT_DEPTH") return text == "0"
            return path == "variables" && text ~ /GIT_DEPTH: *["\047]?0|^[*]/
        }
        # TEXT asks for a change request in each alternative. The second pattern is a term
        # that also holds with no request.
        function asks(text,    n, m, i, k, either, both, found) {
            n = split(text, either, /[|]+/)
            for (i = 1; i <= n; i++) {
                found = 0
                m = split(either[i], both, /&&/)
                for (k = 1; k <= m; k++)
                    if (both[k] ~ /(pull|merge)_request|merge_group|CI_MERGE_REQUEST_/ &&
                        both[k] !~ /!= *([^n"\047 ]|n[^u]|["\047][^"\047])|== *(null|false|0([^0-9]|$)|""|\047\047)|(null|false|""|\047\047|(^|[^0-9])0) *==|<|(^|[ {])![^=]|(^|[^a-z_])push([^a-z_]|$)/) found = 1
                if (!found) return 0
            }
            return n > 0
        }
        # The same with groups, each replaced by its own answer, the innermost first. A
        # JSON list that names another event asks for none.
        function only_requests(text,    at, size, done, n, i, name) {
            while (match(text, /\[[^][]*\]/)) {
                at = RSTART
                size = RLENGTH
                n = split(substr(text, at + 1, size - 2), name, ",")
                for (i = 1; i <= n; i++) if (name[i] !~ /(pull|merge)_request|merge_group|CI_MERGE_REQUEST_/) break
                done = done substr(text, 1, at - 1) (n && i > n ? substr(text, at, size) : " other ")
                text = substr(text, at + size)
            }
            text = done text
            while (match(text, /[(][^()]*[)]/)) {
                at = RSTART
                size = RLENGTH
                text = substr(text, 1, at - 1) (asks(substr(text, at + 1, size - 2)) ? " pull_request " : " other ") substr(text, at + size)
            }
            return asks(text)
        }
        function start(name, way, text) {
            if (!((name, way) in starts)) { sjob[++ns] = name; sway[ns] = way }
            starts[name, way] = substr(starts[name, way] " " text, 1, 2000)
        }
        # Note a GitHub `if`, a GitLab `rules` item or an `only` ref.
        function read_start(name, inner, value,    n, i, part, way) {
            if (inner == "if") { start(name, inner, value); return }
            if (inner ~ /^only(\/refs)?(\/[0-9]+)?$/) {
                n = 1
                if (index(value, "{") == 1) value = match(value, /refs: *(\[[^]]*|[^,}]*)/) ? substr(value, RSTART + 5, RLENGTH - 5) : ""
                sub(/^ +/, "", value)
                part[1] = value
                if (value ~ /^\[/) n = split(value, part, "[][,\"\047 ]+")
                for (i = 1; i <= n; i++) if (part[i] != "") start(name, "only " part[i], part[i])
                return
            }
            if (inner !~ /^rules(\/|$)/ || value ~ /^[*!]/) return # not an alias
            n = split(inner, part, "/")
            if (n < 3) { # a flow map, or a flow list of them
                n = index(value, "{") ? split(value, part, /[}] *, *[{]/) : 0
                for (i = 1; i <= n; i++) {
                    way = match(part[i], /(^|[^a-z_])if: *("([^"\\]|\\.)*"|\047[^\047]*\047|[^,]*)/) ? substr(part[i], RSTART, RLENGTH) : ""
                    gsub(/\\/, "", way)
                    start(name, inner " " i, way)
                    if (part[i] ~ /when: *["\047]?never/) never[name, inner " " i] = 1
                }
                return
            }
            way = part[1] "/" part[2]
            start(name, way, part[3] == "if" ? value : "")
            if (part[3] == "when" && value == "never") never[name, way] = 1
        }
        # A job that only change requests start, whichever way it starts, has a base.
        function find_bases(    i, name) {
            for (i = 1; i <= ns; i++) {
                name = sjob[i]
                if ((name, sway[i]) in never) continue
                if (!(name in based)) based[name] = 1
                if (!only_requests(starts[name, sway[i]])) based[name] = 0
            }
        }
        function job(    n, part, name, inner, head, choice, run) {
            n = split(where, part, "/")
            if (gitlab) {
                if (part[1] ~ /^(stages|default|variables|include|workflow|image|services|cache|before_script|after_script|spec)$/) return
                name = part[1]
                inner = substr(where, length(name) + 2)
            } else {
                if (part[1] != "jobs" || n < 2) return
                name = part[2]
                inner = substr(where, length(name) + 7)
            }
            if (!(name in line)) { line[name] = number; jobs[++nj] = name }
            head = inner
            sub(/\/.*/, "", head)
            if (name ~ /^gate$|(^|[^a-z])((merge|pr|ci)[-_]?gate|all-green|ci-(ok|success|pass(ed)?)|required-checks)([^a-z]|$)/) named[name] = 1
            if (inner ~ /(^|\/)name$/) return # a label, whatever command it quotes
            if (head == "needs") needs[name] = 1
            if (inner == "if" && tolower(value) ~ /always *[(] *[)]/) always[name] = 1
            if (tolower(value) ~ /needs[^ ]*result|tojson *[(] *needs *[)]/) result[name] = 1
            read_start(name, inner, value)
            # A condition says whether something runs, not which range it scans.
            choice = (inner ~ /(^|\/)if$/ || head == "rules" || head == "only") ? "" : value
            gsub(/[|][|] *(true|:|exit|return|echo|printf)([;&]|[^A-Za-z0-9_;&|"\047]([^;&|"\047]|"[^"]*"|\047[^\047]*\047)*|$)/, " ", choice)
            if (choice ~ /(^|[ ;&|])(if|case) |:-|:[+]|[|][|]/ &&
                tolower(choice) ~ /(^|[^a-z])(base|before|after|from|since|start|first|prev|previous|parent|sha|ref|range|commits?|event|log-opts)([^a-z]|$)/) decides[name] = 1
            if (inner ~ /uses$/) {
                if (index(value, "/checkout@")) checkout[name] = 1
                if (index(value, "/gitleaks-action")) action[name] = 1
            }
            if ((inner ~ /\/fetch-depth$/ && value == "0") || (inner ~ /\/with$/ && value ~ /fetch-depth: *["\047]?0|^[*]/) ||
                index(value, "--unshallow") || inner == "extends" || inner == "<<" || full_depth(inner, value)) deep[name] = 1
            run = unsaid(value)
            if (run ~ ("(^|[ ;&|(/])gitleaks +" flags "(detect|git|dir|directory|file|protect)([ ;&|)]|$)")) {
                scans[name]++
                if (run ~ ("gitleaks +" flags "(dir|directory|file|protect)([ ;&|)]|$)|--no-git|--staged")) tree[name]++
                else if (run ~ /([^ \/.="\047]|[^ =]["\047])[.][.]([^\/]|$)|=["\047]?[.][.][^\/ ."\047]/) ranged[name]++
                if (run ~ /HEAD~1?([^0-9~]|$)|HEAD\^|--log-opts[= ]["\047]?-(n *)?1(["\047 ]|$)/) newest[name] = 1
            }
        }
        function triggers(event) {
            return where ~ /^on(\/[^\/]*)?$/ && (substr(where, 3) " " value) ~ ("(^|[^a-z_])" event "([^a-z_]|$)")
        }
        function pin_row(list, problem) {
            if (size[list]) out(file, "unpinned-ci-dependency", size[list] " " problem " (" some(list) ") [core.md section 3]")
        }
        function secret_row(    i, j, commits, last, shallow, files, text) {
            commits = last = shallow = files = 0
            find_bases()
            for (i = 1; i <= nj; i++) {
                j = jobs[i]
                if (!scans[j] && !action[j]) continue
                if (scans[j] && tree[j] == scans[j]) { files = 1; continue }
                if ((gitlab || checkout[j]) && !(all_deep || deep[j])) shallow = 1
                if (newest[j]) last = 1
                else if (scans[j] && on_push && !decides[j] && !based[j] && ranged[j] + tree[j] == scans[j]) commits = 1
            }
            # Alphabetical, as the Python twin sorts them.
            text = ""
            if (commits) text = text "; it has no full-history branch for a push with no base"
            if (files) text = text "; it reads files and no commits"
            if (last) text = text "; it reads only the last commit"
            if (shallow) text = text "; the checkout is shallow"
            if (text != "") out(file, "partial-secret-scan", "The gitleaks job does not cover the whole change: " substr(text, 3) ". Scan base..HEAD on a full checkout, or everything with no base [core.md section 3]")
        }
        function finish(    i, j) {
            if (file == "") return
            pin_row("loose", "action(s) not pinned to a 40-character commit SHA")
            pin_row("silent", "pinned action(s) with no version comment")
            pin_row("floating", "CI image(s) with no exact version tag or digest")
            secret_row()
            if (gitlab || !on_pr) return
            if (nj > 1 && first == "") { first = file; first_jobs = nj }
            for (i = 1; i <= nj; i++) {
                j = jobs[i]
                if (needs[j] && always[j] && result[j]) gated = 1
                else if (near == "" && (named[j] || (needs[j] && (always[j] || result[j])))) {
                    near = file
                    near_line = line[j]
                    near_gaps = (needs[j] ? "" : ", needs") (always[j] ? "" : ", if: always()") (result[j] ? "" : ", a check of every needs result")
                }
            }
        }
        BEGIN { flags = "((-[bcfilrs]|--(baseline-path|config|exit-code|gitleaks-ignore-path|log-level|report-format|report-path|source)) +[^- ][^ ]* +|-[^ ]+ +)*" }
        $1 == "@" {
            finish()
            gitlab = ($2 == "gitlab")
            file = $3
            nj = ns = on_pr = all_deep = 0
            on_push = gitlab
            split("", raw); split("", size); split("", nums); split("", line); split("", jobs)
            split("", named); split("", needs); split("", always); split("", result); split("", decides)
            split("", checkout); split("", action); split("", deep); split("", scans); split("", tree)
            split("", ranged); split("", newest); split("", starts); split("", never); split("", based)
            next
        }
        $1 == "R" { raw[$2] = $3; next }
        {
            row()
            pins()
            job()
            if (triggers("push")) on_push = 1
            if (triggers("pull_request")) on_pr = 1
            if (full_depth(where, value) || (where ~ /^(before_script|default)(\/|$)/ && index(value, "--unshallow"))) all_deep = 1
        }
        END {
            finish()
            if (gated || first == "") exit
            if (near != "") out(near, "incomplete-merge-gate", "The job at line " near_line " looks like the merge gate but lacks " substr(near_gaps, 3) ": a skipped or unread result counts as passed [core.md section 3]")
            else out(first, "incomplete-merge-gate", first_jobs " pull-request jobs and no merge gate: add one job with needs, if: always() and a check of every needs result [core.md section 3]")
        }'
}

emit_rows() { # stdin: file, category, evidence, certainty
    local f category evidence certainty
    while IFS="$TAB" read -r f category evidence certainty; do
        emit "$f" "$category" "$evidence" "$certainty"
    done
}

# Text that says "security" and scans nothing: a token permission, an option of
# another tool (`docker run --security-opt`), a printed message.
drop_non_scans() {
    command sed -E "s/security-events *:|--security[a-z-]*|(^|[^A-Za-z0-9_-])(echo|printf) ([$][(][^()]*[)]|[^;&|()\"']|\"[^\"]*\"|'[^']*')*([\"'][^;&|()]*)?/ /g"
}

scan_ci_hooks() {
    local hook_shape_cert=HIGH own reached
    if [ "$hook_cut" -eq 1 ] || [ "$hook_cert" = MEDIUM ]; then hook_shape_cert=MEDIUM; fi
    if [ -n "$HOOK_FILE" ]; then
        scan_entries | emit_rows
        scan_stages
    fi
    scan_versions | emit_rows
    scan_ci | emit_rows
    own="$(printf '%s\n' "$ci_own" | drop_non_scans)"
    reached="$(printf '%s\n' "$ci_run" | drop_non_scans)"
    if [ -n "$ci_files" ] && ! runs "$own" "$reached" "$SECURITY_RX"; then
        emit "$ci_target" "missing-ci-config" \
            "CI has no security stage: add a job that scans the change for secrets and audits dependencies [core.md section 3]" "$ci_cert"
    fi
}

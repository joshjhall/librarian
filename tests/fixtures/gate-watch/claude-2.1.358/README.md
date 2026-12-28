# Pane captures: Claude Code 2.1.358

Each `.txt` is the unedited output of `tmux capture-pane -p` (each `.ansi`, of
`capture-pane -p -e`, which keeps the colours) against a real
Claude Code **2.1.358** session (Linux, tmux 3.5a, captured 2026-12-28,
issue #1792). The sessions ran in a scratch directory with simple prompts. The two
`api-error-*` screens came from a local stub server that returned that status.

`tests/gate-watch/35-current-rendering.sh` classifies every file here and fails
if one is not listed there. To cover a later version, add a sibling directory
named after it. Do not edit these files: hand-written panes have led to wrong
conclusions before (#986).

| Files | Screen |
| --- | --- |
| `question-single*` | One question: first row, multi-select, write-in row, Submit row |
| `form-*` | Two or more questions, including the review screen |
| `*-narrow*` | The same at 40 to 50 columns: hints dropped, footer or bar wrapped, header clipped |
| `*-wide-clipped` | 120 columns, 14 rows: options clipped, header kept |
| `*-agent-running` | A background agent is running: its roster is not painted under a modal |
| `permission-*`, `plan-gate` | The other human gates |
| `idle*`, `working`, `unknown-command`, `api-error-*` | Panes with no gate |
| `mode-*` | The mode footers other than auto |
| `prompt-*.ansi` | The input line: suggestion, typed, empty, message queued |
| `background-shell`, `own-work-*` | Waiting on its own shell, monitor, workflow or agent |

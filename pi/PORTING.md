# Porting kru to Pi

How `scripts/build-pi.sh` turns kru, a Claude Code plugin, into a Pi package. Everything here is generated from kru's own files on each build; nothing is kept as a hand-edited copy.

Checked against Pi 1.10.0 (`@earendil-works/pi-coding-agent`) and pi-subagents 0.90.0.

## Why pi-subagents

Pi ships no subagents: its README lists sub-agents among the features it leaves to extensions. kru's seats only work when a session can hand a task to another agent with its own prompt, model and tools, so the package depends on [pi-subagents](https://github.com/nicobailon/pi-subagents) (MIT), which adds a `subagent` tool and reads agent definitions from installed packages. `scripts/install-pi.sh` installs a pinned version of it next to the kru package.

## Layout

| Built path | Source | What Pi does with it |
|---|---|---|
| `package.json` | `VERSION` | Pi package manifest: `pi.skills` points at `./skills`, `pi-subagents.agents` at `./agents`. No extensions |
| `skills/<name>/SKILL.md` | `skills/<name>/SKILL.md` | a skill named `kru:<name>`, run as `/skill:kru:<name>` |
| `skills/<name>/…` | the rest of each skill folder | read on demand from the skill body |
| `agents/<seat>.md` | `agents/<seat>.md` | a pi-subagents agent, `kru.<seat>`, started with `subagent` |
| `ROSTER.md`, `SOURCES.md`, `TRACKER.md`, `PREFERENCES.md` | same | read by skills and seats; ROSTER's model section is regenerated |
| `references/`, `scripts/asset/`, `scripts/kru-store.sh`, `scripts/kru-merge-lines.sh` | same | standards and helpers skills point at |
| `LICENSE`, `NOTICE`, `VERSION` | same | |
| `.kru-pi-build` | generated | marks a tree the build may replace |

No `hooks/` and no extension ship. Pi has no hook files: its equivalent is a TypeScript extension, and kru's hooks are written for Claude Code's hook events. The package is hooks-free, like the other harness builds' hooks-free mode.

## Skills

| kru | Pi build | Why |
|---|---|---|
| `name: <dir>` | `name: kru:<dir>` | keeps kru's names apart from other packages' skills. Pi warns that `:` is outside its name pattern and loads the skill anyway |
| `description:` (folded or wrapped) | one JSON-quoted line | Pi's 1024-character limit is checked by the build |
| `disable-model-invocation: true` | kept | Pi honors it: the model never loads those 33 skills itself, and `/skill:kru:<name>` still runs them |
| `allowed-tools:`, `user-invocable:` | dropped | they name Claude Code tools or have no Pi meaning |
| `license:`, `metadata:`, `compatibility:` | kept | |

## Seats

| kru seat frontmatter | pi-subagents agent | Notes |
|---|---|---|
| `name: <seat>` | `name: <seat>` plus `package: kru` | registers as `kru.<seat>`; pi-subagents also resolves the bare name when no other agent has it, so kru's prose naming `code-reviewer` still works. None of the 41 names clash with pi-subagents' own agents |
| `model: claude-…` | `model: vercel-ai-gateway/<id>` | from `pi/models.json`; see `pi/MODELS.md` |
| `effort: <level>` | `thinking: <level>` | `max` becomes `xhigh`; no effort, no `thinking` line |
| `tools: …` | `tools: …` in Pi names | see below. A builder with no tools line gets `read, bash, edit, write, grep, find, ls`, because a pi-subagents tools line is a strict allowlist |
| `memory:`, `experimental:` | dropped | Claude Code only |
| any other key | the build stops | a key such as `disallowedTools` narrows a seat; dropping it silently would ship the seat with more tools |
| | `systemPromptMode: replace`, `inheritProjectContext: true`, `inheritSkills: true` | the seat body is the whole system prompt, as in Claude Code, and the seat still sees the repo's AGENTS.md and the session's skills |

Seat tools, name by name:

| Claude Code | Pi |
|---|---|
| Read, Skill | `read` (a skill is a file to read) |
| Grep | `grep` |
| Glob | `find` |
| Bash, WebFetch | `bash` (a page is fetched with `curl`) |
| Edit, MultiEdit, NotebookEdit | `edit` |
| Write | `write` |
| WebSearch, TodoWrite, ToolSearch, AskUserQuestion, `mcp__*` | dropped: no Pi built-in, and no MCP server wired for seats (see *Not ported*) |

Read-only seats also get `ls`. A tool name the table does not know stops the build.

## Prose

Rewritten in every skill and seat document the model reads:

| kru text | Pi build |
|---|---|
| `` `Agent` `` | `` `subagent` `` |
| `` `SendMessage` `` | `` `subagent` `resume` `` |
| `` `TaskOutput` `` / `` `TaskStop` `` | `` `bg_wait` `` / `` `subagent` `interrupt` `` |
| `` `TaskCreate` ``, `` `TaskUpdate` ``, `` `TaskList` ``, `` `TaskGet` ``, `` `TodoWrite` `` | a todo file |
| `` `Explore` `` / `` `Plan` `` | the `scout` subagent / a planning subagent |
| `` `WebFetch` `` / `` `WebSearch` `` | `` `bash` (`curl`) `` / a web search |
| `` `AskUserQuestion` `` | a question in your reply |
| `` `ToolSearch` `` | `` `tool_search` `` |
| other backticked Claude Code tool names | the Pi tool from the seat table |
| `/kru:<name>` | `/skill:kru:<name>` |
| `claude-opus-…`, Opus, `` `sonnet` `` and the other Claude model names | `vercel-ai-gateway/<id>` from `pi/models.json`'s `prose` row |
| `${CLAUDE_PLUGIN_ROOT}` | the `--root` path, or `<plugin-root>` with a one-line note saying it is the kru package directory |

Skills that use these words as another platform's vocabulary keep their tool names: Cloudflare's `Agent` and `Workflow` classes in `workers-best-practices`, `agents-sdk`, `cloudflare`, `durable-objects` and `nextjs-on-cloudflare`; Go's `Read` in `go`; and `update`, `eval-review` and `sky`, which document Claude Code itself. Those three also keep their `/kru:` commands, since a Claude Code session runs them.

`roster`, `update` and `writing-for-agents` keep their Claude model names. They write and record the upstream seat files, whose `model:` lines stay Claude ids that `pi/models.json` maps at build time, so a seat hired here needs a row in `pi/models.json` too (the build stops without one).

Two targeted rewords replace the task-tools passages in `lead` and `setup` with a todo file; `setup`'s also names a hook script the package does not ship. Each reword must match its source exactly or the build stops, so an upstream edit to that passage shows up as a failed sync instead of a stale sentence.

`ROSTER.md`'s *Model tiers* section is replaced by a table of the roster model each seat runs on. Its start and end anchors must both be found or the build stops.

"Claude Code" as the name of a product (in `SOURCES.md`, `ROSTER.md`, `sky`, `update`, `claude-code-delegation` and a few seats) is left as written: those passages describe Claude Code as a tool to run or a source, not the session's own tools.

## Install

`scripts/install-pi.sh [--agent-dir <dir>] <built-tree>` first reads `settings.json` and `config.json` and stops, with nothing installed, on a file it cannot merge into. Then, in this order:

1. `extensions/subagent/config.json`, merged: `parallel.concurrency`, `globalConcurrencyLimit` and `maxActiveAsyncRunsPerSession` at 2, and `scheduledRuns.enabled` off. At most two seats run at once. It is written before any Pi call, so a config it cannot write stops the install with Pi untouched.
2. Extra `pi-subagents` pins are dropped from `settings.json` directly, keeping the first: with several pins Pi loads the first and keeps only that version on disk. Pi matches packages by name, so `pi remove` of one pin would remove them all.
3. `pi install npm:pi-subagents@0.90.0` (`PI_SUBAGENTS_VERSION` overrides), which replaces a kept pin of any other version in place, a newer one included, and keeps its filters: the seats are built for the pinned version. If the download fails, the old pin still works.
4. `pi install` of the built tree, as a local package. Pi loads it in place, so rebuilding the same path updates the install.

Each install is read back from `settings.json`, since Pi can say Installed and save nothing.

It never writes `auth.json` and never changes `defaultProvider` or `defaultModel`. It only reports whether a `vercel-ai-gateway` credential is present: an `auth.json` entry, or `AI_GATEWAY_API_KEY` in the installer's environment. Without one, Pi loads the skills and the seats and fails a seat run with an authentication error. A rerun installs nothing twice.

## Checks

| Check | What it proves |
|---|---|
| `build-pi.sh --check <dir>` | the manifest and its build marker; no hooks or extensions; every skill built and named `kru:`; descriptions within 1024 characters; 41 seats with `package: kru`, roster models and Pi tool names only; no `memory`, `experimental` or `effort`; the ROSTER table; no `CLAUDE_PLUGIN_ROOT`, Claude model name or alias, or backticked Claude Code tool name left; a root note wherever `<plugin-root>` appears in a markdown file, and every `<plugin-root>/<path>`, in any text file, present in the package |
| `build-pi.sh --live-check <dir>` | the tree has a build marker and skills, and Pi itself, in a throwaway agent dir, loads the tree over RPC (`get_commands`) and lists every `skill:kru:*` the build wrote |
| `scripts/build-pi.test.sh` | on the real tree, so prose the rewrites miss turns it red on purpose: the layout, byte-identical rebuilds, every seat on its own `pi/models.json` row and, when not run as root, an output folder it cannot read, write beside or move aside. On synthetic seats, skills and files added to a copy: each rewrite rule on input known to need it, each content stop, a late failure that exits 1 and leaves the previous tree byte for byte, and a failing case for each `--check` rule. The installer, `--live-check`, `--verify` and the probe run against stub Pis, including ones that match pins by trimmed name as Pi does and that say Installed while saving nothing. The test file names every case. Not covered: the Python version check, the rollback when the final rename fails (it needs fault injection), and three `--live-check` stops: no Pi found, a Pi that gives no `get_commands` answer, and the 120-second timeout |
| `scripts/probe-pi-models.sh` | each roster model answers through the gateway (needs a credential) |

`scripts/verify.sh` runs `build-pi.sh --verify`, which builds a symbolic and a resolved tree, checks both, and live-checks when a Pi binary is found.

## Not ported

- **Hooks.** The lead gate, handoff check, brainstorm lock, dispatch log and store sync have no Pi counterpart here.
- **Web tools in seats.** WebFetch becomes `bash`, so a seat fetches a page with `curl`; WebSearch is gone.
- **MCP tools in seat tool lists.** Dropped. pi-subagents accepts `mcp:<server>/<tool>` entries, but the servers kru's seats name (context7, chrome-devtools) are not configured for Pi sessions here, so the reviewers, the planner, `visual-reviewer` and `accessibility-reviewer` run without them. Map them in `SEAT_TOOLS` once a Pi setup has those servers.
- **Plugin settings.** kru's settings screen has no Pi counterpart.

## Known limits

- **The `kru:` prefix.** Pi's skill-name rule wants lowercase letters, digits and hyphens, so it logs a warning for each of the 127 `kru:` names and loads them anyway. The prefix stays because every other harness uses it, and tools that filter skills by name match on it. `--live-check` counts loaded skills and does not read these warnings.
- **Seats start dormant on some models.** Under pi-subagents' automatic tool activation, a session may start with only `subagents_enable`; the model calls it once before the first `subagent` call.
- **`deepseek/deepseek-v4.1-flash-1214` needs an online catalog.** Pi 1.10.0's bundled model list predates it, so the five seats on it resolve only after Pi has refreshed its model catalog online once (`models-store.json` in the agent dir). `--live-check` runs offline and does not resolve seat models.
- **`update` names `${CLAUDE_PLUGIN_ROOT}` as a Claude Code term.** Its feature table lists the variable as something Claude Code provides; the build turns it into the package path like every other mention. `update` describes Claude Code, so a Pi session has no use for that row.

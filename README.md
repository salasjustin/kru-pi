<picture>
  <source media="(prefers-color-scheme: dark)" srcset="brand/kru-header-dark.svg">
  <source media="(prefers-color-scheme: light)" srcset="brand/kru-header-light.svg">
  <img alt="kru" src="brand/kru-header-light.svg">
</picture>

*(said “crew”)*

**kru for Pi.** Your engineering department, as a [Pi](https://github.com/earendil-works/pi) package: kru's skills, and its specialist seats as subagents, each pinned to a model on the Vercel AI Gateway.

This repo tracks [kru](https://github.com/ap-justin/kru), the Claude Code plugin, as its `upstream` remote. Nothing is ported by hand: `scripts/build-pi.sh` generates the Pi package from kru's own files, so a merge from upstream plus a rebuild brings in every new skill and seat.

Pi has no subagents of its own, so the seats run on [pi-subagents](https://github.com/nicobailon/pi-subagents), which the installer adds at a pinned version.

## Install

You need bash, Python 3.11 or later, `jq`, the `pi` CLI, and a Vercel AI Gateway key.

```bash
git clone https://github.com/salasjustin/kru-pi && cd kru-pi
tree="$HOME/.local/share/kru-pi/package"
bash scripts/build-pi.sh --root "$tree" "$tree"
bash scripts/install-pi.sh "$tree"
```

`install-pi.sh` caps pi-subagents at two seats running at once, then runs `pi install npm:pi-subagents@0.90.0` and `pi install <the built tree>`. Pi loads the tree in place, so rebuilding into the same folder updates the install. The installer never changes your default model and never writes `auth.json`.

Give Pi the gateway key once, as the `vercel-ai-gateway` provider (Pi's provider docs cover `auth.json` and `/login`). Without a key, the skills load and every seat run fails with an authentication error.

Other commands:

```bash
bash scripts/build-pi.sh /tmp/kru-pi                         # build with a symbolic <plugin-root>
bash scripts/build-pi.sh --check /tmp/kru-pi                 # offline checks verify runs on a build
bash scripts/build-pi.sh --live-check /tmp/kru-pi            # load it in Pi with a throwaway agent dir and list its skills
bash scripts/install-pi.sh --agent-dir <dir> <built-tree>    # install into another Pi agent dir
bash scripts/probe-pi-models.sh                              # one short prompt to each roster model
bash scripts/verify.sh                                       # every check, the Pi build included
```

`--live-check`, `--verify`, the installer and the probe use `pi` from `PATH`, or the binary `PI_BIN` names. Without either, `--verify` runs the offline checks and says it skipped the Pi one.

## Use

- **127 skills**, run as `/skill:kru:<name>`. Start with `/skill:kru:lead`, which scopes the work and routes it to the right seat. The model can also load a skill by itself, except the 33 that kru keeps manual-only (`reflect` and `text-fix` among them): those run only when you call them.
- **41 seats** as pi-subagents agents named `kru.<seat>`, started with the `subagent` tool (`subagent({ agent: "kru.code-reviewer", task: "…" })`; the bare seat name works too). Each seat keeps its prompt, its tool list mapped to Pi tool names, and its effort as a thinking level.
- **No hooks.** Pi has no hook files, so the lead gate, the handoff check and kru's other hooks are not part of this build.

## Models

Seats run on two Vercel Token Pass models, picked by benchmark score per dollar: the five judgment seats (`planner`, `architecture-reviewer`, `code-reviewer`, `ux-auditor`, `conversion-copywriter`) and two vision seats (`visual-reviewer`, `accessibility-reviewer`) on `moonshotai/kimi-k3.1-pro`; the other 34 builders, tooling, test and checklist seats on `deepseek/deepseek-v4.1-flash-1214`. That is the same lineup as `kru-opencode`. `pi/MODELS.md` has the bench table, prices and reasons. To move a seat, edit `pi/models.json` and rebuild.

## Keeping up with kru

An hourly workflow (`.github/workflows/sync-upstream.yml`) keeps the fork current. It fetches kru's `main` and, if there is anything new, merges it, runs `scripts/verify.sh`, and pushes the merge to `main`. When the merge conflicts or verify fails, it pushes nothing, opens an issue titled `Upstream sync blocked` (or comments on the open one) with the upstream sha, the failed step and the last 80 lines of its output, and fails the run. The next successful sync closes that issue. A seat added upstream fails verify until it has a row in `pi/models.json`.

To update an install by hand:

```bash
git fetch upstream && git merge upstream/main
bash scripts/verify.sh && bash scripts/build-pi.sh --root "$tree" "$tree" && bash scripts/install-pi.sh "$tree"
```

Of kru's own files, only this README and one line of `scripts/verify.sh` (the Pi build step) differ. `.gitattributes` keeps the README on merges; turn that on once per clone with `git config merge.ours.driver true`. Everything else Pi-specific (`pi/`, `scripts/*-pi*.sh`, `.gitattributes` and the sync workflow) is in paths upstream never touches.

`pi/PORTING.md` has the full layout and every rewrite rule.

## License

Same as kru: see `LICENSE` and `NOTICE`.

# Seat models

Every kru seat runs as a pi-subagents agent pinned to one model on the Vercel AI Gateway (Pi provider `vercel-ai-gateway`). `pi/models.json` is the source: `scripts/build-pi.sh` writes each seat's `model:` line from it, rewrites kru's Claude model names in prose to its `prose` entries, and refuses to build when a seat has no row, a row names a seat that does not exist, or a model is outside `roster`.

The lineup matches `kru-opencode`: two Token Pass models, chosen by benchmark score per dollar. Kimi K3.1 Pro carries judgment and vision; DeepSeek V4.1 Flash 1214 carries UI, coding and mechanical seats.

## Roster

Prices from Token Pass (USD per million tokens):

| Model | Input | Cached input | Output | Context | Max output | Vision | Notes |
|---|---|---|---|---|---|---|---|
| `moonshotai/kimi-k3.1-pro` | 2.00 | 0.20 | 10.00 | 1M | 262k | yes | strongest reasoning on the roster |
| `deepseek/deepseek-v4.1-flash-1214` | 0.15 | 0.003 | 0.60 | 1M | 262k | yes | pinned December weights, fast, parallel tool calls |

`pi/models.json` `roster` names only these two, and every seat and prose tier maps to one of them.

## Bench evidence (checked 2026-12-31)

Mixed independent and vendor runs; compare within a row, not across harnesses.

| Benchmark | Kimi K3.1 Pro | DeepSeek V4.1 Flash 1214 |
|---|---|---|
| AA Intelligence Index v5.1 (max) | **43** | 39.6–40 |
| Terminal-Bench 4.1 — Vals, mini-SWE-agent | **64.1%** | 44.95% |
| Terminal-Bench 4.1 — AA (max) | **69.2%** | 55.6% |
| Terminal-Bench 4.1 — vendor (max) | **68.2%** | 61.1% |
| Terminal-Bench 4.1 — cost / test (Vals) | $4.57 | **$0.68** |
| LMArena WebDev (max) | 1682 | **1696** |
| Vibe Code Bench v1.1.1 — Vals, OpenHands | 71.5% | **72.9%** |
| AutomationBench-AA v1.5 | 73.3% | **75.8%** |
| MMMU-Pro (max, no tools) | **84.1%** | ~80.6% (est.) |

Sources: Artificial Analysis model pages and leaderboards, Vals AI leaderboards, the LMArena WebDev leaderboard (Dec 23, 2026 snapshot), Hugging Face model cards for both models, and the Token Pass price table supplied 2026-12-31. Where vendor and independent runs disagree on the same benchmark, both rows are kept rather than averaged.

## Value

DeepSeek is 13x cheaper on input, 17x cheaper on output and 66x cheaper on cached input for 93% of Kimi's AA index. It leads the two on LMArena WebDev (1696), Vibe Code Bench (72.9%) and AutomationBench-AA (75.8%), and Vals reports $0.68 per Terminal-Bench 4.1 task against $4.57 for Kimi.

## Seats

| Model | Seats | Why |
|---|---|---|
| `moonshotai/kimi-k3.1-pro` | `planner`, `architecture-reviewer`, `code-reviewer`, `ux-auditor`, `conversion-copywriter` | judgment seats: their calls gate everyone else's work, and they run once per turn; Kimi leads on AA index, Terminal-Bench 4.1 and MMMU-Pro |
| `moonshotai/kimi-k3.1-pro` | `visual-reviewer`, `accessibility-reviewer` | the two seats that judge rendered screenshots: Kimi leads on MMMU-Pro (83.9 AA / 84.1 vendor) |
| `deepseek/deepseek-v4.1-flash-1214` | the remaining 34 seats: `react-ui-builder`, `svelte-ui-builder`, `web-components-builder`, `hono-ui-builder`, `motion-designer`, all framework/API/data/auth/payments/platform/tooling seats, `test-writer`, `toolchain-engineer`, `vercel-perf-optimizer` and `dispatch-auditor` | the high-volume builder and execution tier: top of the two on the web/coding/agent boards at a fraction of the token price |

That is 7 seats on Kimi K3.1 Pro and 34 on DeepSeek V4.1 Flash 1214. Seats with an upstream `effort:` keep it as pi-subagents `thinking:` (`high` on `planner`, `code-reviewer`, `architecture-reviewer` and `ux-auditor`; `medium` on `toolchain-engineer`, `vercel-perf-optimizer` and `dispatch-auditor`); the rest run at the model's default.

Prose that names a Claude tier maps the same way: Fable and Opus to `moonshotai/kimi-k3.1-pro`, Sonnet and Haiku to `deepseek/deepseek-v4.1-flash-1214`.

## Pins and spare models

- **`deepseek-v4.1-flash-1214`, not a floating alias.** The pinned id keeps the seat's weights stable and allows the full 262k output ceiling.
- **Only two models remain on the roster.** GLM-5.4, GLM-5.3-Flash, Kimi K3, the DeepSeek aliases/older weights and Amazon Ergo are off the list: GLM-5.4 and GLM-5.3-Flash lose on score per dollar to DeepSeek, Kimi K3 is older and dearer than K3.1 Pro, and the aliases move weights under the seats.

## Probes

`scripts/probe-pi-models.sh` sends one short prompt to each roster model through the Pi CLI and prints one line per model. Run it with an agent dir that holds a `vercel-ai-gateway` credential:

```bash
PI_BIN=/path/to/pi bash scripts/probe-pi-models.sh --agent-dir ~/.pi/agent
```

## Remapping

Edit the row in `pi/models.json`, run `bash scripts/build-pi.sh --verify`, and update the tables above. A new model goes into `roster` first. The check fails on a seat left without a row, so a seat added upstream stops the build until it is placed here.

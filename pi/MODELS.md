# Seat models

Every kru seat runs as a pi-subagents agent pinned to one model on the Vercel AI Gateway (Pi provider `vercel-ai-gateway`). `pi/models.json` is the source: `scripts/build-pi.sh` writes each seat's `model:` line from it, rewrites kru's Claude model names in prose to its `prose` entries, and refuses to build when a seat has no row, a row names a seat that does not exist, or a model is outside `roster`.

## Roster

The eight models this fork may use, with prices from the live gateway catalog (`https://ai-gateway.vercel.sh/v1/models`, read 2026-12-20), in USD per million tokens:

| Model | Input | Output | Context | Max output | Vision | Notes |
|---|---|---|---|---|---|---|
| `zai/glm-5.3` | 1.40 | 4.40 | 1M | 1M | no | software-engineering and agent model, text only |
| `zai/glm-5.3-flash` | 0.15 | 0.50 | 1M | 131k | yes | small and fast, vision and video input |
| `moonshotai/kimi-k3` | 3.00 | 15.00 | 1M | 131k | yes | |
| `moonshotai/kimi-k3.1-pro` | 2.00 | 10.00 | 1M | 262k | yes | strongest reasoning on the roster |
| `deepseek/deepseek-v4.1-flash` | 0.30 | 1.20 | 1M | 32k | yes | moving alias, routes to the 1214 weights |
| `deepseek/deepseek-v4.1-flash-1017` | 0.30 | 1.20 | 1M | 262k | yes | October weights |
| `deepseek/deepseek-v4.1-flash-1214` | 0.25 | 1.00 | 1M | 262k | yes | December weights, parallel tool calls |
| `amazon/ergo-1.0` | 1.00 | 3.00 | 1M | 131k | no | reasoning effort low to max, text only |

## Method

Each seat keeps the reasoning level and the capabilities its upstream tier and job need, at the lowest cost that still meets them:

1. **Reasoning.** kru's judgment seats (opus, `effort: high`: plan, architecture, code and UX review) set the bar for the whole team, so they get the strongest reasoner, Kimi K3.1 Pro. Builders run on opus upstream too but follow a plan and check their own work against tests, so a strong coding model below the top reasoner is enough.
2. **Capability.** A seat that reads a mockup, a screenshot or a rendered page needs vision. That rules out GLM-5.3 and Ergo for UI builders, motion and visual or accessibility review.
3. **Cost.** Among the models that pass 1 and 2, take the cheapest, judged mainly on output price because seats write more than they read.

## Seats

| Model | Seats | Why |
|---|---|---|
| `moonshotai/kimi-k3.1-pro` | planner, architecture-reviewer, code-reviewer, ux-auditor | judgment seats; their calls gate everyone else's work |
| `moonshotai/kimi-k3.1-pro` | react-ui-builder, svelte-ui-builder, hono-ui-builder, web-components-builder, motion-designer | opus-tier builders that work from mockups and screenshots: the cheapest opus-grade model with vision (Kimi K3 costs more; the flash models are sonnet- and haiku-grade) |
| `zai/glm-5.3` | better-auth-specialist, chariot-specialist, cloudflare-builder, express-builder, extension-builder, fly-platform-engineer, go-fullstack-builder, hono-builder, nextjs-builder, node-developer, nowpayments-specialist, paypal-specialist, postgres-architect, python-developer, quickbooks-specialist, react-router-builder, sanity-builder, sqlite-architect, stripe-specialist, sveltekit-builder, tanstack-start-builder, turso-specialist, vercel-platform-engineer, zapier-specialist, zig-developer | opus-tier builders with no visual input: a coding and agent model at under half Kimi K3.1 Pro's output price, with a 1M output ceiling for long builds |
| `deepseek/deepseek-v4.1-flash-1214` | test-writer, toolchain-engineer, vercel-perf-optimizer, visual-reviewer, accessibility-reviewer | sonnet-tier seats with bounded jobs; vision for the two reviewers that read rendered pages |
| `amazon/ergo-1.0` | conversion-copywriter | read-only prose seat: needs reasoning, not vision or code edits, and costs less than GLM-5.3 |
| `zai/glm-5.3-flash` | dispatch-auditor | haiku-tier checklist seat: the cheapest model on the roster |

That is 9 + 25 + 5 + 1 + 1 = 41 seats. Seats with an upstream `effort:` keep it as pi-subagents `thinking:` (`max` becomes `xhigh`); the rest run at the model's default.

Prose that names a Claude tier maps the same way: Fable and Opus to `moonshotai/kimi-k3.1-pro`, Sonnet to `deepseek/deepseek-v4.1-flash-1214`, Haiku to `zai/glm-5.3-flash`.

## Pins and unused models

- **`deepseek-v4.1-flash-1214`, not the alias.** The alias moves when DeepSeek ships new weights, which would change a seat's behavior with no commit here. It also caps output at 32k tokens against 262k for the pinned id, and costs more (0.30/1.20 against 0.25/1.00).
- **`deepseek-v4.1-flash-1017`** carries no seat. It is the rollback pin if the 1214 weights regress: change the five seats' rows to it and rebuild.
- **`moonshotai/kimi-k3`** carries no seat: Kimi K3.1 Pro is newer, reasons better and is cheaper on both input and output.
- **The alias** carries no seat for the reasons above. All three stay on the roster so a later remap can use them without a roster change.

## Probes

`scripts/probe-pi-models.sh` sends one short prompt to each roster model through the Pi CLI and prints one line per model. Run it with an agent dir that holds a `vercel-ai-gateway` credential:

```bash
PI_BIN=/path/to/pi bash scripts/probe-pi-models.sh --agent-dir ~/.pi/agent
```

The first run on 2026-12-20 reached the gateway for all eight ids and got an authentication error back for each one, so the models themselves are not yet confirmed. Rerun it once a credential with quota is in place and record the result here.

## Remapping

Edit the row in `pi/models.json`, run `bash scripts/build-pi.sh --verify`, and update the tables above. A new model goes into `roster` first. The check fails on a seat left without a row, so a seat added upstream stops the build until it is placed here.

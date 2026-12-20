#!/bin/bash
# tests for build-pi.sh and install-pi.sh: the build is repeatable, every seat lands on a roster model,
# the check catches what the build must never leave, and the installer changes only what it says.
# run: bash scripts/build-pi.test.sh. no test needs a real pi: install-pi.sh runs against a stub PI_BIN
set -u
here=$(cd "$(dirname "$0")" && pwd)
root=$(dirname "$here")
build="$here/build-pi.sh"
install="$here/install-pi.sh"

sandbox=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$sandbox"' EXIT
pass=0 fail=0
report() {
  if [ "$2" = true ]; then pass=$((pass + 1)); else
    fail=$((fail + 1))
    printf 'FAIL: %s\n  %s\n' "$1" "$3"
  fi
}
check() { report "$1" "$( (eval "$2") && echo true || echo false)" "${3:-}"; }

out="$sandbox/out"
bash "$build" "$out" >/dev/null 2>&1
check "builds a Pi package manifest with skills and pi-subagents agents" 'jq -e ".name == \"kru-pi\" and .version == \"$(cat "$root/VERSION")\" and .pi.skills == [\"./skills\"] and .[\"pi-subagents\"].agents == [\"./agents\"] and (.keywords | index(\"pi-package\"))" "$out/package.json" >/dev/null'
check "the build passes its own check" 'bash "$build" --check "$out" >/dev/null 2>&1'

cp -R "$out" "$sandbox/first"
bash "$build" "$out" >/dev/null 2>&1
check "a rebuild is byte-identical" 'diff -r "$sandbox/first" "$out" >/dev/null'

want=$(ls "$root/skills" | wc -l | tr -d ' ')
seats=$(ls "$root/agents" | wc -l | tr -d ' ')
check "every skill folder is built" '[ "$(ls "$out/skills" | wc -l | tr -d " ")" = "$want" ]'
check "every seat is built" '[ "$(ls "$out/agents" | wc -l | tr -d " ")" = "$seats" ]'
check "no hooks and no extensions ship" '[ ! -e "$out/hooks" ] && [ ! -e "$out/extensions" ]'
check "skills keep the kru: prefix" 'grep -qx "name: kru:lead" "$out/skills/lead/SKILL.md"'
check "a manual-only skill keeps disable-model-invocation" 'grep -qx "disable-model-invocation: true" "$out/skills/reflect/SKILL.md"'
check "no skill keeps allowed-tools or user-invocable" '! grep -rlqE "^(allowed-tools|user-invocable):" "$out/skills" --include=SKILL.md'
check "a review seat is read-only, on its roster model, with its thinking pin" '
  grep -qx "model: vercel-ai-gateway/moonshotai/kimi-k3.1-pro" "$out/agents/code-reviewer.md" \
  && grep -qx "thinking: high" "$out/agents/code-reviewer.md" \
  && grep -qx "tools: read, grep, find, bash, ls" "$out/agents/code-reviewer.md" \
  && grep -qx "package: kru" "$out/agents/code-reviewer.md"'
check "a builder gets every Pi tool and no thinking pin" '
  grep -qx "tools: read, bash, edit, write, grep, find, ls" "$out/agents/node-developer.md" \
  && ! grep -q "^thinking:" "$out/agents/node-developer.md"'
check "every seat model is in pi/models.json roster" '
  for f in "$out"/agents/*.md; do
    m=$(sed -n "s/^model: vercel-ai-gateway\///p" "$f")
    jq -e --arg m "$m" ".roster | index(\$m)" "$root/pi/models.json" >/dev/null || exit 1
  done'
check "Claude Code-only seat keys are dropped" '! grep -lqE "^(memory|experimental|effort):" "$out"/agents/*.md'
check "ROSTER.md carries the seat-to-model table" 'grep -q "^| Seat(s) | \`model:\` |" "$out/ROSTER.md"'
check "a symbolic root comes with its note" 'grep -q "kru package directory" "$out/agents/planner.md"'

res="$sandbox/res"
bash "$build" --root /opt/kru-pi "$res" >/dev/null 2>&1
check "--root writes the path and no placeholder" '! grep -rq "<plugin-root>" "$res" && grep -q "/opt/kru-pi/references/" "$res/agents/planner.md"'
check "--root needs an absolute path" 'bash "$build" --root rel "$sandbox/x" >/dev/null 2>&1; [ $? = 64 ]'

bad="$sandbox/bad"; cp -R "$out" "$bad"
printf '\nRun this on claude-opus-5-5.\n' >> "$bad/skills/lead/SKILL.md"
check "the check catches a Claude model name" '! bash "$build" --check "$bad" >/dev/null 2>&1'
bad2="$sandbox/bad2"; cp -R "$out" "$bad2"
sed -i "s#^model: .*#model: vercel-ai-gateway/openai/gpt-x#" "$bad2/agents/planner.md"
check "the check catches a seat off the roster" '! bash "$build" --check "$bad2" >/dev/null 2>&1'
bad3="$sandbox/bad3"; cp -R "$out" "$bad3"
printf '\nUse the `Agent` tool.\n' >> "$bad3/skills/lead/SKILL.md"
check "the check catches a Claude Code tool name" '! bash "$build" --check "$bad3" >/dev/null 2>&1'

mkdir -p "$sandbox/foreign" && touch "$sandbox/foreign/keep"
check "the build refuses a directory it did not make" '! bash "$build" "$sandbox/foreign" >/dev/null 2>&1 && [ -f "$sandbox/foreign/keep" ]'

# a copy of the source tree with one seat removed from the model map must not build
src="$sandbox/src"; mkdir -p "$src"
tar -C "$root" --exclude=.git -cf - . | tar -C "$src" -xf -
jq 'del(.seats.planner)' "$root/pi/models.json" > "$src/pi/models.json"
check "a seat with no model row stops the build" '! bash "$src/scripts/build-pi.sh" "$sandbox/nomodel" >/dev/null 2>&1'

# install-pi.sh against a stub pi that records its arguments and edits settings like pi install
stub="$sandbox/pi"
cat > "$stub" <<'SH'
#!/bin/bash
echo "$*" >> "$STUB_LOG"
[ "$1" = --agent-dir ] && { dir=$2; shift 2; }
case $1 in
  install) python3 -I - "$dir/settings.json" "$2" <<'PY'
import json, sys
p = sys.argv[1]
try: s = json.load(open(p))
except FileNotFoundError: s = {}
s.setdefault("packages", []).append(sys.argv[2])
json.dump(s, open(p, "w"))
PY
  ;;
esac
SH
chmod +x "$stub"
agent="$sandbox/agent"; mkdir -p "$agent"
echo '{"defaultProvider":"openai-codex","defaultModel":"m","packages":[]}' > "$agent/settings.json"
export STUB_LOG="$sandbox/stub.log"
PI_BIN="$stub" bash "$install" --agent-dir "$agent" "$res" > "$sandbox/install.out" 2>&1
check "the installer adds pi-subagents (pinned) and the kru package" 'jq -e ".packages == [\"npm:pi-subagents@0.90.0\", \"$res\"]" "$agent/settings.json" >/dev/null' "$(cat "$sandbox/install.out")"
check "the installer leaves the default provider and model alone" 'jq -e ".defaultProvider == \"openai-codex\" and .defaultModel == \"m\"" "$agent/settings.json" >/dev/null'
check "the installer caps dispatch at two and turns schedules off" 'jq -e ".parallel.concurrency == 2 and .globalConcurrencyLimit == 2 and .maxActiveAsyncRunsPerSession == 2 and .scheduledRuns.enabled == false" "$agent/extensions/subagent/config.json" >/dev/null'
check "the installer never writes auth.json" '[ ! -e "$agent/auth.json" ]'
: > "$STUB_LOG"
PI_BIN="$stub" bash "$install" --agent-dir "$agent" "$res" >/dev/null 2>&1
check "a rerun installs nothing twice" '! grep -q install "$STUB_LOG"'
check "the installer refuses a tree build-pi.sh did not make" '! PI_BIN="$stub" bash "$install" --agent-dir "$agent" "$sandbox/foreign" >/dev/null 2>&1'

echo "build-pi tests: $pass passed, $fail failed"
[ "$fail" = 0 ]

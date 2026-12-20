#!/bin/bash
# tests for build-pi.sh, install-pi.sh and probe-pi-models.sh: the build is repeatable and atomic,
# every seat lands on its own row of pi/models.json, the check catches what the build must never leave,
# and the installer changes only what it says. rewrite rules are tested on synthetic seats and files
# added to a copy of the tree, so an upstream edit to kru's prose does not turn this suite red.
# run: bash scripts/build-pi.test.sh. no test needs a real pi: the scripts run against stub PI_BINs
set -u
here=$(cd "$(dirname "$0")" && pwd)
root=$(dirname "$here")
build="$here/build-pi.sh"
install="$here/install-pi.sh"
probe="$here/probe-pi-models.sh"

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
# edit a file in place with a python expression over its text `t` (portable, unlike sed -i)
edit() { python3 -I -c 'import re, sys; p = sys.argv[1]; t = open(p).read(); open(p, "w").write(eval(sys.argv[2]))' "$1" "$2"; }

# ---- the real tree: structure ----------------------------------------------------------------
out="$sandbox/out"
bash "$build" "$out" >/dev/null 2>&1
check "builds a Pi package manifest with skills and pi-subagents agents" 'jq -e ".name == \"kru-pi\" and .version == \"$(cat "$root/VERSION")\" and .pi.skills == [\"./skills\"] and .[\"pi-subagents\"].agents == [\"./agents\"] and (.keywords | index(\"pi-package\"))" "$out/package.json" >/dev/null'
check "the build passes its own check" 'bash "$build" --check "$out" >/dev/null 2>&1'

cp -R "$out" "$sandbox/first"
touch "$out/stale"
bash "$build" "$out" >/dev/null 2>&1
check "a rebuild is byte-identical and replaces the whole tree it made" 'diff -r "$sandbox/first" "$out" >/dev/null && [ ! -e "$out/stale" ]'

want=$(ls "$root/skills" | wc -l | tr -d ' ')
seats=$(ls "$root/agents" | wc -l | tr -d ' ')
check "every skill folder is built" '[ "$(ls "$out/skills" | wc -l | tr -d " ")" = "$want" ]'
check "every seat is built" '[ "$(ls "$out/agents" | wc -l | tr -d " ")" = "$seats" ]'
check "no hooks and no extensions ship" '[ ! -e "$out/hooks" ] && [ ! -e "$out/extensions" ]'
check "every skill is named kru:<folder>" '
  for f in "$out"/skills/*/SKILL.md; do d=$(basename "$(dirname "$f")"); grep -qx "name: kru:$d" "$f" || exit 1; done'
check "manual-only skills stay manual-only" '
  for f in $(grep -l "^disable-model-invocation: true" "$root"/skills/*/SKILL.md); do
    grep -qx "disable-model-invocation: true" "$out/skills/$(basename "$(dirname "$f")")/SKILL.md" || exit 1; done'
check "no skill keeps allowed-tools or user-invocable" '! grep -rlqE "^(allowed-tools|user-invocable):" "$out/skills" --include=SKILL.md'
check "every seat takes its row of pi/models.json" '
  for f in "$out"/agents/*.md; do
    s=$(basename "$f" .md)
    w=$(jq -r --arg s "$s" ".provider + \"/\" + .seats[\$s]" "$root/pi/models.json")
    grep -qx "model: $w" "$f" && grep -qx "package: kru" "$f" || exit 1
  done'
check "Claude Code-only seat keys are dropped" '! grep -lqE "^(memory|experimental|effort):" "$out"/agents/*.md'
check "ROSTER.md carries the seat-to-model table" 'grep -q "^| Seat(s) | \`model:\` |" "$out/ROSTER.md"'

res="$sandbox/res"
bash "$build" --root /opt/kru-pi "$res" >/dev/null 2>&1
check "--root writes the path and no placeholder" '! grep -rq "<plugin-root>" "$res" && grep -rq "/opt/kru-pi/" "$res"'
check "--root needs an absolute path" 'bash "$build" --root rel "$sandbox/x" >/dev/null 2>&1; [ $? = 64 ]'
check "the built tree is readable by others under a usual umask" '(umask 022; bash "$build" "$sandbox/modes" >/dev/null 2>&1) && [ -n "$(find "$sandbox/modes" -maxdepth 0 -perm -005)" ]'

mkdir -p "$sandbox/foreign" && touch "$sandbox/foreign/keep"
check "the build refuses a directory it did not make" '! bash "$build" "$sandbox/foreign" >/dev/null 2>&1 && [ -f "$sandbox/foreign/keep" ]'

# ---- the rewrite rules, on synthetic inputs in a copy of the tree ----------------------------
src="$sandbox/src"; mkdir -p "$src"
tar -C "$root" --exclude=.git -cf - . | tar -C "$src" -xf -
seat() {  # seat <name> <tools line or empty> <effort or empty> <body>
  { echo "---"; echo "name: $1"; echo "description: A test seat."
    [ -n "$2" ] && echo "tools: $2"; echo "model: claude-opus-5-5"; [ -n "$3" ] && echo "effort: $3"
    echo "---"; printf '%s\n' "$4"; } > "$src/agents/$1.md"
}
seat zz-reader 'Read, Grep, Glob, WebFetch, Skill, mcp__x__y' high 'Use the `Agent` tool on claude-opus-5-5. See ${CLAUDE_PLUGIN_ROOT}/references/x.md.'
seat zz-builder '' '' 'Build it.'
seat zz-max '' max 'Think hard.'
first=$(jq -r '.roster[0]' "$root/pi/models.json")
jq --arg f "$first" '.roster += ["test/only-reader"] | .seats["zz-reader"] = "test/only-reader"
  | .seats["zz-builder"] = $f | .seats["zz-max"] = $f' "$root/pi/models.json" > "$src/pi/models.json"
printf 'A bare `Bash` waits. Run `claude -p "/kru:reflect"`.\n' > "$src/skills/sky/zz.md"
printf 'Pin `claude-opus-5-5`, never the `opus` alias.\n' > "$src/skills/roster/zz.md"
printf 'Use `Bash` on claude-opus-6 and Opus, then /kru:reflect.\n' > "$src/skills/lead/zz.md"
syn="$sandbox/syn"
bash "$src/scripts/build-pi.sh" "$syn" >/dev/null 2>&1
opus=$(jq -r '.provider + "/" + .prose.opus' "$root/pi/models.json")
check "the synthetic tree builds and passes its check" 'bash "$src/scripts/build-pi.sh" --check "$syn" >/dev/null 2>&1'
check "a read-only seat maps its tools, drops MCP, fetches with bash and keeps its thinking pin" '
  grep -qx "tools: read, grep, find, bash, ls" "$syn/agents/zz-reader.md" && grep -qx "thinking: high" "$syn/agents/zz-reader.md"'
check "each seat takes its own model row" '
  grep -qx "model: vercel-ai-gateway/test/only-reader" "$syn/agents/zz-reader.md" \
  && [ "$(grep -rlx "model: vercel-ai-gateway/test/only-reader" "$syn/agents" | wc -l | tr -d " ")" = 1 ]'
check "a builder gets every Pi tool and no thinking pin" '
  grep -qx "tools: read, bash, edit, write, grep, find, ls" "$syn/agents/zz-builder.md" && ! grep -q "^thinking:" "$syn/agents/zz-builder.md"'
check "effort max becomes thinking xhigh" 'grep -qx "thinking: xhigh" "$syn/agents/zz-max.md"'
check "a seat body gets Pi tool and model names and a noted symbolic root" '
  f="$syn/agents/zz-reader.md"; grep -q "the \`subagent\` tool on $opus\." "$f" \
  && grep -q "<plugin-root>/references/x.md" "$f" && grep -q "kru package directory" "$f"'
check "a skill that documents Claude Code keeps its tool names and /kru: commands" 'cmp -s "$src/skills/sky/zz.md" "$syn/skills/sky/zz.md"'
check "a seat-authoring skill keeps its Claude model names" 'cmp -s "$src/skills/roster/zz.md" "$syn/skills/roster/zz.md"'
check "any other skill gets Pi tool, model and command names" '
  grep -qxF "Use \`bash\` on $opus and $opus, then /skill:kru:reflect." "$syn/skills/lead/zz.md"'

# ---- build failures --------------------------------------------------------------------------
cp "$src/pi/models.json" "$sandbox/models.keep"
jq 'del(.seats["zz-builder"])' "$sandbox/models.keep" > "$src/pi/models.json"
check "a seat with no model row stops the build, saying which" 'bash "$src/scripts/build-pi.sh" "$sandbox/nomodel" 2>&1 | grep -q "seats without a model \[.zz-builder.\]"'
# a seat whose tool has no Pi mapping fails after every skill is written: the old tree must survive
seat zz-bad 'Read, Frobnicate' '' 'x'
jq --arg f "$first" '.seats["zz-bad"] = $f' "$sandbox/models.keep" > "$src/pi/models.json"
cp -R "$syn" "$sandbox/kept"
bash "$src/scripts/build-pi.sh" "$sandbox/kept" > "$sandbox/late.out" 2>&1
check "a build that fails late leaves the previous tree whole and no temp dir" '
  grep -q "has no Pi mapping" "$sandbox/late.out" && diff -r "$syn" "$sandbox/kept" >/dev/null \
  && [ -z "$(ls -A "$sandbox" | grep "^\.kept\.")" ]' "$(cat "$sandbox/late.out")"
rm "$src/agents/zz-bad.md"; cp "$sandbox/models.keep" "$src/pi/models.json"

# ---- the check's failure cases, each on a copy of a good tree that differs by one line ---------
caught() {  # caught <name> <tree> <message>: --check fails on <tree> and says <message>
  bash "$src/scripts/build-pi.sh" --check "$2" > "$sandbox/check.out" 2>&1
  local rc=$? msg=$3
  check "the check catches $1" '[ "$rc" = 1 ] && grep -qF -- "$msg" "$sandbox/check.out"' "$(cat "$sandbox/check.out")"
}
bad() { rm -rf "$sandbox/bad"; cp -R "$syn" "$sandbox/bad"; }
bad; printf '\nRun this on claude-opus-5-5.\n' >> "$sandbox/bad/skills/lead/SKILL.md"
caught "a Claude model name" "$sandbox/bad" "Claude model name"
bad; edit "$sandbox/bad/agents/zz-builder.md" 're.sub(r"(?m)^model: .*", "model: vercel-ai-gateway/openai/gpt-x", t)'
caught "a seat off the roster" "$sandbox/bad" "is not a roster model"
bad; printf '\nUse the `Agent` tool.\n' >> "$sandbox/bad/skills/lead/SKILL.md"
caught "a Claude Code tool name" "$sandbox/bad" "Claude Code tool name"
bad; printf '\nRun <plugin-root>/scripts/kru-store.sh.\n' > "$sandbox/bad/skills/lead/zz.md"
caught "<plugin-root> with no note" "$sandbox/bad" "with no note"
bad; printf 'cd "$CLAUDE_PLUGIN_ROOT"\n' >> "$sandbox/bad/scripts/kru-store.sh"
caught "CLAUDE_PLUGIN_ROOT left in a script" "$sandbox/bad" "CLAUDE_PLUGIN_ROOT left"
bad; edit "$sandbox/bad/agents/zz-reader.md" 't.replace("thinking: high", "thinking: max")'
caught "a thinking level Pi lacks" "$sandbox/bad" "is not a Pi level"
bad; edit "$sandbox/bad/agents/zz-reader.md" 't.replace("tools: read,", "tools: web_fetch, read,")'
caught "a tool Pi lacks" "$sandbox/bad" "must be Pi built-ins only"
bad; rm "$sandbox/bad/ROSTER.md"
caught "a missing ROSTER.md, without a traceback" "$sandbox/bad" "no seat-to-model table"

# ---- install-pi.sh, against a stub pi that records its arguments and edits settings like Pi ------
stub="$sandbox/pi"
cat > "$stub" <<'SH'
#!/bin/bash
echo "$*" >> "$STUB_LOG"
[ "$1" = --agent-dir ] && { dir=$2; shift 2; }
case $1 in
  install|remove) python3 -I - "$dir/settings.json" "$1" "$2" <<'PY'
import json, os, sys
p, verb, src = sys.argv[1:]
try: s = json.load(open(p))
except FileNotFoundError: s = {}
pk = s.setdefault("packages", [])
if verb == "remove":
    s["packages"] = [x for x in pk if x != src]
else:
    # Pi stores a local path relative to the settings file
    pk.append(src if src.startswith("npm:") else os.path.relpath(src, os.path.dirname(p)))
json.dump(s, open(p, "w"))
PY
  ;;
esac
SH
chmod +x "$stub"
export STUB_LOG="$sandbox/stub.log"
inst() { PI_BIN="$stub" env -u PI_SUBAGENTS_VERSION -u AI_GATEWAY_API_KEY bash "$install" "$@"; }
mode() { python3 -I -c 'import os, sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777))' "$1"; }

agent="$sandbox/agent"; mkdir -p "$agent/extensions/subagent"
echo '{"defaultProvider":"openai-codex","defaultModel":"m","packages":["npm:pi-subagents@0.80.0"]}' > "$agent/settings.json"
echo '{"parallel":{"timeoutMs":5},"agentOverrides":{"x":1}}' > "$agent/extensions/subagent/config.json"
chmod 644 "$agent/extensions/subagent/config.json"
rel_res=$(python3 -I -c 'import os, sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$res" "$agent")
inst --agent-dir "$agent" "$res" > "$sandbox/install.out" 2>&1
check "the installer replaces another pi-subagents pin and adds the kru package" 'jq -e --arg r "$rel_res" ".packages == [\"npm:pi-subagents@0.90.0\", \$r]" "$agent/settings.json" >/dev/null' "$(cat "$sandbox/install.out")"
check "the installer leaves the default provider and model alone" 'jq -e ".defaultProvider == \"openai-codex\" and .defaultModel == \"m\"" "$agent/settings.json" >/dev/null'
check "the installer merges dispatch caps of two and schedules off into the existing config" '
  jq -e ".parallel.concurrency == 2 and .parallel.timeoutMs == 5 and .agentOverrides.x == 1 and .globalConcurrencyLimit == 2 and .maxActiveAsyncRunsPerSession == 2 and .scheduledRuns.enabled == false" "$agent/extensions/subagent/config.json" >/dev/null \
  && [ "$(mode "$agent/extensions/subagent/config.json")" = 0o644 ]'
check "the installer never writes auth.json and reports the missing credential" '[ ! -e "$agent/auth.json" ] && grep -q "^vercel-ai-gateway: no credential" "$sandbox/install.out"'
: > "$STUB_LOG"
inst --agent-dir "$agent" "$res" >/dev/null 2>&1
rerun=$?
check "a rerun succeeds and installs nothing twice" '[ "$rerun" = 0 ] && ! grep -qE "install|remove" "$STUB_LOG"'
: > "$STUB_LOG"; cp "$agent/settings.json" "$sandbox/settings.before"
check "the installer refuses a tree build-pi.sh did not make, and touches nothing" '
  ! inst --agent-dir "$agent" "$sandbox/foreign" 2> "$sandbox/refuse.err" \
  && grep -q "is not a tree built by build-pi.sh" "$sandbox/refuse.err" \
  && [ ! -s "$STUB_LOG" ] && cmp -s "$agent/settings.json" "$sandbox/settings.before"'

agent2="$sandbox/agent2"; mkdir -p "$agent2"
echo '{"vercel-ai-gateway":{}}' > "$agent2/auth.json"
inst --agent-dir "$agent2" "$res" > "$sandbox/install2.out" 2>&1
check "the installer sees a credential in auth.json" 'grep -q "^vercel-ai-gateway: credential configured" "$sandbox/install2.out"'
agent3="$sandbox/agent3"; mkdir -p "$agent3"
PI_BIN="$stub" PI_SUBAGENTS_VERSION=9.9.9 bash "$install" --agent-dir "$agent3" "$res" >/dev/null 2>&1
check "PI_SUBAGENTS_VERSION picks the pinned version" 'jq -e ".packages[0] == \"npm:pi-subagents@9.9.9\"" "$agent3/settings.json" >/dev/null'

# ---- probe-pi-models.sh, against a stub pi that fails one model ----------------------------------
pstub="$sandbox/pi-probe"
printf '#!/bin/bash\necho "$*" >> "$STUB_LOG"\ncase "$*" in *glm-5.3-flash*) echo "401 nope"; exit 1;; esac\necho OK\n' > "$pstub"
chmod +x "$pstub"
: > "$STUB_LOG"
PI_BIN="$pstub" bash "$probe" --agent-dir "$agent" zai/glm-5.3 zai/glm-5.3-flash > "$sandbox/probe.out" 2>&1
prc=$?
check "the probe exits 1 when a model fails and passes the agent dir and gateway model" '
  [ "$prc" = 1 ] && grep -q -- "--agent-dir $agent .*--model vercel-ai-gateway/zai/glm-5.3 " "$STUB_LOG" \
  && grep -q "zai/glm-5.3-flash .*rc=1" "$sandbox/probe.out"' "$(cat "$sandbox/probe.out")"
check "the probe exits 0 when every model answers" 'PI_BIN="$pstub" bash "$probe" zai/glm-5.3 >/dev/null 2>&1'
check "the probe rejects --agent-dir without a path and unknown flags" '
  PI_BIN="$pstub" bash "$probe" --agent-dir >/dev/null 2>&1; a=$?
  PI_BIN="$pstub" bash "$probe" --bogus >/dev/null 2>&1; b=$?
  [ "$a" = 64 ] && [ "$b" = 64 ]'

echo "build-pi tests: $pass passed, $fail failed"
[ "$fail" = 0 ]

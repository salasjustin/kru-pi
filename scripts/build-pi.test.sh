#!/bin/bash
# tests for build-pi.sh, install-pi.sh and probe-pi-models.sh: the build is repeatable and atomic,
# every seat lands on its own row of pi/models.json, the check catches what the build must never leave,
# and the installer changes only what it says. rewrite rules are tested on synthetic seats and files
# added to a copy of the tree. the real tree is built and checked too, so upstream prose the build
# does not handle turns this suite red on purpose.
# run: bash scripts/build-pi.test.sh. no test needs a real pi: the scripts run against stub PI_BINs
set -u
unset CDPATH                          # an exported CDPATH makes cd print, and $(cd …) capture it
here=$(cd "$(dirname "$0")" && pwd)
root=$(dirname "$here")
build="$here/build-pi.sh"
install="$here/install-pi.sh"
probe="$here/probe-pi-models.sh"

sandbox=$(cd "$(mktemp -d)" && pwd -P)
trap 'chmod -R u+rwx "$sandbox" 2>/dev/null; rm -rf "$sandbox"' EXIT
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
bash "$build" "$out" > "$sandbox/base.out" 2>&1; brc=$?
check "the real tree builds" '[ "$brc" = 0 ]' "$(cat "$sandbox/base.out")"
# every later check reads this tree, so a broken build reports its cause once instead of 40 times
[ "$brc" = 0 ] || { echo "build-pi tests: stopped, the real tree does not build"; exit 1; }
check "builds a Pi package manifest with skills and pi-subagents agents" 'jq -e ".name == \"kru-pi\" and .version == \"$(cat "$root/VERSION")\" and .pi.skills == [\"./skills\"] and .[\"pi-subagents\"].agents == [\"./agents\"] and (.keywords | index(\"pi-package\"))" "$out/package.json" >/dev/null'
bash "$build" --check "$out" > "$sandbox/check-real.out" 2>&1; crc=$?
check "the build passes its own check" '[ "$crc" = 0 ]' "$(cat "$sandbox/check-real.out")"

cp -R "$out" "$sandbox/first"
touch "$out/stale"
bash "$build" "$out" >/dev/null 2>&1
check "a rebuild is byte-identical and replaces the whole tree it made" 'diff -r "$sandbox/first" "$out" >/dev/null && [ ! -e "$out/stale" ]'

# count what the build counts: skill folders with a SKILL.md, seat files
want=$(ls "$root"/skills/*/SKILL.md | wc -l | tr -d ' ')
seats=$(ls "$root"/agents/*.md | wc -l | tr -d ' ')
check "every skill folder is built" '[ "$(ls "$out"/skills/*/SKILL.md | wc -l | tr -d " ")" = "$want" ]'
check "every seat is built" '[ "$(ls "$out"/agents/*.md | wc -l | tr -d " ")" = "$seats" ]'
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
check "a --root tree passes its own check" 'bash "$build" --check "$res" >/dev/null 2>&1'
rm -rf "$sandbox/resbad"; cp -R "$res" "$sandbox/resbad"; printf '\nRun /opt/kru-pi/hooks/nope.sh.\n' >> "$sandbox/resbad/ROSTER.md"
check "the check catches a --root path the package does not ship" '
  ! bash "$build" --check "$sandbox/resbad" 2> "$sandbox/resbad.err" && grep -qF "/opt/kru-pi/hooks/nope.sh is not in the package" "$sandbox/resbad.err"'
# the last two exist inside the package once the second slash or the `..` is dropped
for esc in '/opt/kru-pi/../res/ROSTER.md' '/opt/kru-pi//etc/passwd' '/opt/kru-pi//ROSTER.md' '/opt/kru-pi/..'; do
  rm -rf "$sandbox/resesc"; cp -R "$res" "$sandbox/resesc"; printf '\nSee %s first\n' "$esc" >> "$sandbox/resesc/ROSTER.md"
  bash "$build" --check "$sandbox/resesc" > "$sandbox/resesc.err" 2>&1; escrc=$?
  check "the check refuses a --root path that leaves the package: $esc" '
    [ "$escrc" = 1 ] && grep -qF "$esc is not in the package" "$sandbox/resesc.err"' "$(cat "$sandbox/resesc.err")"
done
check "--root needs an absolute path" 'bash "$build" --root rel "$sandbox/x" >/dev/null 2>&1; [ $? = 64 ]'
check "the built tree is readable by others under a usual umask" '(umask 022; bash "$build" "$sandbox/modes" >/dev/null 2>&1) && [ -n "$(find "$sandbox/modes" -maxdepth 0 -perm -005)" ]'

# a plain npm package with no build marker: only the marker can tell it from a kru-pi tree
mkdir -p "$sandbox/foreign" && touch "$sandbox/foreign/keep"
echo '{"name":"x","keywords":["pi-package"]}' > "$sandbox/foreign/package.json"
cp -R "$sandbox/foreign" "$sandbox/foreign.before"
bash "$build" "$sandbox/foreign" > "$sandbox/foreign.out" 2>&1; frc=$?
check "the build refuses a directory it did not make, says why and touches nothing" '
  [ "$frc" = 1 ] && grep -q "is not a kru-pi build" "$sandbox/foreign.out" \
  && diff -r "$sandbox/foreign.before" "$sandbox/foreign" >/dev/null && [ -z "$(ls -A "$sandbox" | grep "^\.foreign\.")" ]' "$(cat "$sandbox/foreign.out")"
mkdir "$sandbox/empty"
check "the build accepts an existing empty directory" 'bash "$build" "$sandbox/empty" >/dev/null 2>&1 && [ -f "$sandbox/empty/.kru-pi-build" ]'
check "the build names a PI_BIN that is a directory" '
  PI_BIN="$sandbox" bash "$build" --live-check "$out" > "$sandbox/pibin.out" 2>&1; [ $? = 1 ] && grep -q "is not an executable file" "$sandbox/pibin.out"'
# a relative PI_BIN still runs: live-check starts Pi from a temp dir. this stub lists no skills
mkdir -p "$sandbox/bin"
printf '#!/bin/bash\necho %s\n' "'{\"type\":\"response\",\"command\":\"get_commands\",\"success\":true,\"data\":{\"commands\":[]}}'" > "$sandbox/bin/pi-rpc"
chmod +x "$sandbox/bin/pi-rpc"
check "a relative PI_BIN is found from live-check's temp dir" '
  (cd "$sandbox" && PI_BIN=bin/pi-rpc bash "$build" --live-check "$out") > "$sandbox/pirel.out" 2>&1; [ $? = 1 ] && grep -q "loaded 0 of" "$sandbox/pirel.out"' "$(cat "$sandbox/pirel.out" 2>/dev/null)"
check "live-check refuses a package that is not a kru-pi build" '
  PI_BIN="$sandbox/bin/pi-rpc" bash "$build" --live-check "$sandbox/foreign" > "$sandbox/livefor.out" 2>&1; [ $? = 1 ] && grep -q "is not a kru-pi build" "$sandbox/livefor.out"' "$(cat "$sandbox/livefor.out" 2>/dev/null)"
cp -R "$out" "$sandbox/nomark"; rm "$sandbox/nomark/.kru-pi-build"
check "live-check refuses a tree with skills but no build marker" '
  PI_BIN="$sandbox/bin/pi-rpc" bash "$build" --live-check "$sandbox/nomark" 2>&1 | grep -q "is not a kru-pi build"'
printf '#!/nonexistent/interpreter\n' > "$sandbox/bin/pi-broken"; chmod +x "$sandbox/bin/pi-broken"
# a stub Pi that lists every skill of the tree it is given, so --verify can pass end to end
cat > "$sandbox/bin/pi-all" <<'SH'
#!/bin/bash
while [ $# -gt 0 ]; do [ "$1" = -e ] && dir=$2; shift; done
python3 -I -c 'import json, pathlib, sys
cmds = [{"name": "skill:kru:" + p.parent.name, "source": "skill"} for p in pathlib.Path(sys.argv[1]).glob("skills/*/SKILL.md")]
print(json.dumps({"type": "response", "command": "get_commands", "success": True, "data": {"commands": cmds}}))' "$dir"
SH
chmod +x "$sandbox/bin/pi-all"
PI_BIN="$sandbox/bin/pi-all" bash "$build" --verify > "$sandbox/verify.out" 2>&1; vrc=$?
check "--verify builds, checks and live-checks both trees" '
  [ "$vrc" = 0 ] && [ "$(grep -c "^check ok" "$sandbox/verify.out")" = 2 ] && [ "$(grep -c "^live-check ok" "$sandbox/verify.out")" = 2 ]' "$(cat "$sandbox/verify.out")"
check "live-check names a Pi it cannot start" '
  PI_BIN="$sandbox/bin/pi-broken" bash "$build" --live-check "$out" > "$sandbox/livebrk.out" 2>&1; [ $? = 1 ] && grep -q "could not run" "$sandbox/livebrk.out" && ! grep -q Traceback "$sandbox/livebrk.out"' "$(cat "$sandbox/livebrk.out" 2>/dev/null)"
# an exported CDPATH that holds a scripts/ dir would send the script's own cd elsewhere
mkdir -p "$sandbox/cdp/scripts"
check "the build runs by a relative path with CDPATH exported" '(cd "$root" && CDPATH="$sandbox/cdp" bash scripts/build-pi.sh "$sandbox/cdpout" >/dev/null 2>&1) && [ -f "$sandbox/cdpout/.kru-pi-build" ]'
# file system refusals: one line naming the path, no traceback. root ignores modes, so these skip there
if [ "$(id -u)" != 0 ]; then
  oneline() { [ "$1" = 1 ] && grep -q "^build-pi: " "$2" && ! grep -q Traceback "$2"; }
  mkdir "$sandbox/deny" && chmod 000 "$sandbox/deny"
  bash "$build" "$sandbox/deny" > "$sandbox/deny.out" 2>&1; drc=$?
  check "an output dir it cannot read stops the build in one line" 'oneline "$drc" "$sandbox/deny.out"' "$(cat "$sandbox/deny.out")"
  mkdir "$sandbox/ro" && chmod 555 "$sandbox/ro"
  bash "$build" "$sandbox/ro/new" > "$sandbox/ro.out" 2>&1; rorc=$?
  check "a parent it cannot write stops the build in one line" 'oneline "$rorc" "$sandbox/ro.out"' "$(cat "$sandbox/ro.out")"
  mkdir "$sandbox/lock" && bash "$build" "$sandbox/lock/t" >/dev/null 2>&1 && chmod 555 "$sandbox/lock/t"
  bash "$build" "$sandbox/lock/t" > "$sandbox/lock.out" 2>&1; lkrc=$?
  check "a tree it cannot move aside stops the build and leaves no temp dir" '
    oneline "$lkrc" "$sandbox/lock.out" && [ "$(ls -A "$sandbox/lock")" = t ]' "$(cat "$sandbox/lock.out"; ls -A "$sandbox/lock")"
  chmod 755 "$sandbox/lock/t"
  mkdir "$sandbox/stuck" && bash "$build" "$sandbox/stuck/t" >/dev/null 2>&1 && chmod 555 "$sandbox/stuck/t/skills/lead"
  bash "$build" "$sandbox/stuck/t" > "$sandbox/stuck.out" 2>&1; strc=$?
  check "a previous tree it cannot remove is reported, and the new tree is in place" '
    [ "$strc" = 0 ] && grep -q "could not remove the previous tree" "$sandbox/stuck.out" && [ -w "$sandbox/stuck/t/skills/lead" ]' "$(cat "$sandbox/stuck.out")"
fi

# ---- the rewrite rules, on synthetic inputs in a copy of the tree ----------------------------
src="$sandbox/src"; mkdir -p "$src"
tar -C "$root" --exclude=.git -cf - . | tar -C "$src" -xf -
seat() {  # seat <name> <tools line or empty> <effort or empty> <body>
  { echo "---"; echo "name: $1"; echo "description: A test seat."
    [ -n "$2" ] && echo "tools: $2"; echo "model: claude-opus-5-5"; [ -n "$3" ] && echo "effort: $3"
    echo "---"; printf '%s\n' "$4"; } > "$src/agents/$1.md"
}
seat zz-reader 'Read, Grep, Glob, WebFetch, Skill, mcp__x__y' high 'Use the `Agent` tool on claude-opus-5-5. See ${CLAUDE_PLUGIN_ROOT}/references/x.md and $CLAUDE_PLUGIN_ROOT/references/y.md.'
touch "$src/references/x.md" "$src/references/y.md"   # --check needs every plugin-root path to exist
seat zz-builder '' '' 'Build it.'
seat zz-max '' max 'Think hard. Use the `Explore` agent.'
edit "$src/agents/zz-max.md" 't.replace("description: A test seat.", "description: Thinks on Opus.")'
# upstream may drop or rename the folders these fixtures sit in; the fixtures must not depend on it
for d in sky roster; do
  [ -f "$src/skills/$d/SKILL.md" ] || { mkdir -p "$src/skills/$d"
    printf -- '---\nname: %s\ndescription: A test skill.\n---\nx\n' "$d" > "$src/skills/$d/SKILL.md"; }
done
mkdir -p "$src/skills/zz-skill"
printf -- '---\nname: zz-skill\ndescription: Runs /kru:reflect on Sonnet.\n---\nx\n' > "$src/skills/zz-skill/SKILL.md"
mkdir -p "$src/skills/zz-tab"
printf -- '---\nname: zz-tab\ndescription: "Tab\there."\n---\nx\n' > "$src/skills/zz-tab/SKILL.md"
first=$(jq -r '.roster[0]' "$root/pi/models.json")
prov=$(jq -r '.provider' "$root/pi/models.json")
# each Claude family gets its own synthetic row, so a rewrite that mixes up tiers shows
jq --arg f "$first" '.roster += ["test/only-reader", "test/opus", "test/sonnet", "test/haiku", "test/fable"]
  | .prose = {opus: "test/opus", sonnet: "test/sonnet", haiku: "test/haiku", fable: "test/fable"}
  | .seats["zz-reader"] = "test/only-reader" | .seats["zz-builder"] = $f | .seats["zz-max"] = $f' \
  "$root/pi/models.json" > "$src/pi/models.json"
printf 'A bare `Bash` waits. Run `claude -p "/kru:reflect"`.\n' > "$src/skills/sky/zz.md"
printf 'Run `Bash` on claude-sonnet-5-5, then /kru:reflect.\n' > "$src/skills/sky/zz2.md"
printf 'Pin `claude-opus-5-5`, never the `opus` alias.\n' > "$src/skills/roster/zz.md"
printf 'Use `Bash` on claude-opus-6 and Opus, then /kru:reflect.\nTiers: %s.\n' \
  'claude-opus-5-5 claude-sonnet-5-5 claude-haiku-5-5 claude-fable-5-2 `opus` `sonnet` `haiku` `fable` Opus 5 Sonnet 5 Claude Haiku 4.5 Fable 5' \
  > "$src/skills/lead/zz.md"
syn="$sandbox/syn"
bash "$src/scripts/build-pi.sh" "$syn" > "$sandbox/syn.out" 2>&1
opus="$prov/test/opus"
bash "$src/scripts/build-pi.sh" --check "$syn" >> "$sandbox/syn.out" 2>&1; src_rc=$?
check "the synthetic tree builds and passes its check" '[ "$src_rc" = 0 ]' "$(cat "$sandbox/syn.out")"
check "a read-only seat maps its tools, drops MCP, fetches with bash and keeps its thinking pin" '
  grep -qx "tools: read, grep, find, bash, ls" "$syn/agents/zz-reader.md" && grep -qx "thinking: high" "$syn/agents/zz-reader.md"'
check "each seat takes its own model row" '
  grep -qx "model: vercel-ai-gateway/test/only-reader" "$syn/agents/zz-reader.md" \
  && [ "$(grep -rlx "model: vercel-ai-gateway/test/only-reader" "$syn/agents" | wc -l | tr -d " ")" = 1 ]'
check "a builder gets every Pi tool and no thinking pin" '
  grep -qx "tools: read, bash, edit, write, grep, find, ls" "$syn/agents/zz-builder.md" && ! grep -q "^thinking:" "$syn/agents/zz-builder.md"'
check "effort max becomes thinking xhigh" 'grep -qx "thinking: xhigh" "$syn/agents/zz-max.md"'
check "a seat description gets roster model names" 'grep -qxF "description: \"Thinks on $prov/test/opus.\"" "$syn/agents/zz-max.md"'
check "a tool rewrite after the drops its doubled article" 'grep -qxF "Think hard. Use the \`scout\` subagent agent." "$syn/agents/zz-max.md"'
check "a skill description gets roster model names and Pi commands" '
  grep -qxF "description: \"Runs /skill:kru:reflect on $prov/test/sonnet.\"" "$syn/skills/zz-skill/SKILL.md"'
check "a seat body gets Pi tool and model names and a noted symbolic root" '
  f="$syn/agents/zz-reader.md"; grep -q "the \`subagent\` tool on $opus\." "$f" \
  && grep -q "<plugin-root>/references/x.md and <plugin-root>/references/y.md" "$f" && grep -q "kru package directory" "$f"'
check "a double-quoted description may hold a tab" 'grep -qxF "description: \"Tab here.\"" "$syn/skills/zz-tab/SKILL.md"'
check "a skill that documents Claude Code keeps its tool names and /kru: commands" 'cmp -s "$src/skills/sky/zz.md" "$syn/skills/sky/zz.md"'
check "a skill that documents Claude Code still gets roster model names" '
  grep -qxF "Run \`Bash\` on $prov/test/sonnet, then /kru:reflect." "$syn/skills/sky/zz2.md"'
check "a seat-authoring skill keeps its Claude model names" 'cmp -s "$src/skills/roster/zz.md" "$syn/skills/roster/zz.md"'
check "any other skill gets Pi tool, model and command names" '
  grep -qxF "Use \`bash\` on $opus and $opus, then /skill:kru:reflect." "$syn/skills/lead/zz.md"'
t4() { printf '%s ' "$prov/test/opus" "$prov/test/sonnet" "$prov/test/haiku" "$prov/test/fable"; }
tiers="$(t4)\`$prov/test/opus\` \`$prov/test/sonnet\` \`$prov/test/haiku\` \`$prov/test/fable\` $(t4)"
check "each Claude family, in each form, maps to its own tier" 'grep -qxF "Tiers: ${tiers% }." "$syn/skills/lead/zz.md"' "$(grep Tiers "$syn/skills/lead/zz.md")"

# ---- build failures --------------------------------------------------------------------------
cp "$src/pi/models.json" "$sandbox/models.keep"
stops() {  # stops <name> <message>: building $src fails with <message> and writes no tree
  rm -rf "$sandbox/stop"
  bash "$src/scripts/build-pi.sh" "$sandbox/stop" > "$sandbox/stop.out" 2>&1
  local rc=$? msg=$2
  check "$1" '[ "$rc" = 1 ] && [ ! -e "$sandbox/stop" ] && grep -qF -- "$msg" "$sandbox/stop.out"' "$(cat "$sandbox/stop.out")"
}
jq 'del(.seats["zz-builder"])' "$sandbox/models.keep" > "$src/pi/models.json"
stops "a seat with no model row stops the build, saying which" "seats without a model ['zz-builder']"
jq '.prose.opus = "x/off-roster"' "$sandbox/models.keep" > "$src/pi/models.json"
stops "a prose model off the roster stops the build" "prose name models outside the roster"
jq --arg f "$first" '.seats["zz-ghost"] = $f' "$sandbox/models.keep" > "$src/pi/models.json"
stops "a model row with no seat stops the build" "rows without a seat ['zz-ghost']"
jq '.seats["zz-builder"] = "x/off-roster"' "$sandbox/models.keep" > "$src/pi/models.json"
stops "a seat model off the roster stops the build" "seats name models outside the roster"
jq --arg f "$first" '.roster += [$f]' "$sandbox/models.keep" > "$src/pi/models.json"
stops "a roster model listed twice stops the build" "roster lists a model twice"
jq 'del(.prose.fable)' "$sandbox/models.keep" > "$src/pi/models.json"
stops "a prose map without every family stops the build" "prose needs exactly opus, sonnet, haiku and fable"
printf '{"provider": "x",,}' > "$src/pi/models.json"
stops "a models.json that is not JSON stops the build in one line" "pi/models.json: "
check "--help works with a broken models.json" 'bash "$src/scripts/build-pi.sh" --help >/dev/null 2>&1'
check "bad flags exit 64 even with a broken models.json" '
  bash "$src/scripts/build-pi.sh" --bogus >/dev/null 2>&1; a=$?; bash "$src/scripts/build-pi.sh" --check >/dev/null 2>&1; b=$?
  [ "$a" = 64 ] && [ "$b" = 64 ]'
jq '.provider = 5' "$sandbox/models.keep" > "$src/pi/models.json"
stops "a models.json value of the wrong type stops the build in one line" "provider must be a string"
jq '.roster[0] = {"id": "x"}' "$sandbox/models.keep" > "$src/pi/models.json"
stops "a roster entry that is not a model id stops the build in one line" "roster a list of model ids"
jq 'del(.seats)' "$sandbox/models.keep" > "$src/pi/models.json"
stops "a models.json missing a key names it" "pi/models.json: no 'seats' key"
cp "$sandbox/models.keep" "$src/pi/models.json"
mkdir -p "$src/skills/zz-nodesc"
printf -- '---\nname: zz-nodesc\n---\nx\n' > "$src/skills/zz-nodesc/SKILL.md"
stops "a skill with no description stops the build, naming it" "skills/zz-nodesc/SKILL.md: no description"
rm -r "$src/skills/zz-nodesc"
stop_skill() {  # stop_skill <test name> <message> <SKILL.md text, or - for a folder with no SKILL.md>
  mkdir -p "$src/skills/zz-sk"
  if [ "$3" = - ]; then printf 'x\n' > "$src/skills/zz-sk/notes.md"; else printf '%s' "$3" > "$src/skills/zz-sk/SKILL.md"; fi
  stops "$1" "$2"
  rm -r "$src/skills/zz-sk"
}
stop_skill "a skill folder with no SKILL.md stops the build, naming it" "skills/zz-sk: no SKILL.md" -
stop_skill "a skill named unlike its folder stops the build" "differs from the folder name" $'---\nname: zz-other\ndescription: A skill.\n---\nx\n'
stop_skill "a skill with no frontmatter stops the build, naming it" "skills/zz-sk/SKILL.md: no frontmatter" $'name: zz-sk\nx\n'
stop_skill "a skill whose frontmatter is not closed stops the build" "skills/zz-sk/SKILL.md: frontmatter not closed" $'---\nname: zz-sk\ndescription: A skill.\nx\n'
for f in lead:"Keep a running worklist" setup:"The lead's board is user-scoped too."; do
  s=${f%%:*} old=${f#*:}
  cp "$src/skills/$s/SKILL.md" "$sandbox/rw.keep"
  edit "$src/skills/$s/SKILL.md" "t.replace(\"$old\", \"Moved upstream.\", 1)"
  stops "an upstream edit to the $s passage Pi rewords stops the build" "rewords that matched nothing"
  cp "$sandbox/rw.keep" "$src/skills/$s/SKILL.md"
done
cp "$src/ROSTER.md" "$sandbox/roster.keep"
edit "$src/ROSTER.md" 't.replace("Fable 5.2 is the premium tier", "Fable 5.2 is the top tier")'
stops "a ROSTER.md with no end anchor stops the build" "the model section needs one"
cp "$sandbox/roster.keep" "$src/ROSTER.md"; printf '\n## Model tiers\n' >> "$src/ROSTER.md"
stops "a ROSTER.md with two start anchors stops the build" "the model section needs one"
cp "$sandbox/roster.keep" "$src/ROSTER.md"
edit "$src/ROSTER.md" 't.replace("Fable 5.2 is the premium tier", "### Upstream note\n\nFable 5.2 is the premium tier")'
stops "a heading inside the ROSTER model section stops the build" "a heading sits between"
cp "$sandbox/roster.keep" "$src/ROSTER.md"
stop_seat() {  # stop_seat <test name> <message> <seat file name> <seat file text>: that seat alone stops the build
  printf '%s' "$4" > "$src/agents/$3.md"
  jq --arg s "$3" --arg f "$first" '.seats[$s] = $f' "$sandbox/models.keep" > "$src/pi/models.json"
  stops "$1" "$2"
  rm "$src/agents/$3.md"; cp "$sandbox/models.keep" "$src/pi/models.json"
}
fm() { printf -- '---\nname: %s\ndescription: %s\nmodel: claude-opus-5-5\n%s---\nx\n' "$@"; }
stop_seat "an effort with no Pi level stops the build" "has no Pi thinking level" zz-e "$(fm zz-e 'A seat.' $'effort: ultra\n')"
stop_seat "a seat named unlike its file stops the build" "differs from the file name" zz-mis "$(fm zz-other 'A seat.' '')"
stop_seat "a tools line that edits stops the build" "a tools line that edits" zz-w "$(fm zz-w 'A seat.' $'tools: Read, Edit\n')"
stop_seat "a quoted value the build cannot read stops it, naming the file" "agents/zz-q.md: description:" zz-q "$(fm zz-q '"bad \q"' '')"
stop_seat "a seat with no description stops the build, naming it" "agents/zz-nd.md: no description" zz-nd "$(printf -- '---\nname: zz-nd\nmodel: claude-opus-5-5\n---\nx\n')"
mkdir -p "$src/skills/zz-long"
printf -- '---\nname: zz-long\ndescription: %s\n---\nx\n' "$(printf 'x%.0s' $(seq 1100))" > "$src/skills/zz-long/SKILL.md"
stops "a skill description over Pi's limit stops the build" "Pi drops a skill over 1024"
rm -r "$src/skills/zz-long"
printf -- '---\nname: zz-narrow\ndescription: A test seat.\nmodel: claude-opus-5-5\ndisallowedTools: Edit, Write\n---\nx\n' > "$src/agents/zz-narrow.md"
jq --arg f "$first" '.seats["zz-narrow"] = $f' "$sandbox/models.keep" > "$src/pi/models.json"
stops "a seat key the build does not know stops it" "['disallowedTools'] has no Pi mapping"
rm "$src/agents/zz-narrow.md"
# a seat whose tool has no Pi mapping fails after every skill is written. one of those skill files
# changes first, so a build that wrote over the old tree in place would show the new byte
seat zz-bad 'Read, Frobnicate' '' 'x'
jq --arg f "$first" '.seats["zz-bad"] = $f' "$sandbox/models.keep" > "$src/pi/models.json"
cp "$src/skills/lead/zz.md" "$sandbox/zz.keep"; printf 'late-marker\n' >> "$src/skills/lead/zz.md"
cp -R "$syn" "$sandbox/kept"
bash "$src/scripts/build-pi.sh" "$sandbox/kept" > "$sandbox/late.out" 2>&1; lrc=$?
check "a build that fails late exits 1, leaves the previous tree whole and no temp dir" '
  [ "$lrc" = 1 ] && grep -q "has no Pi mapping" "$sandbox/late.out" \
  && cmp -s "$syn/skills/lead/zz.md" "$sandbox/kept/skills/lead/zz.md" && diff -r "$syn" "$sandbox/kept" >/dev/null \
  && [ -z "$(ls -A "$sandbox" | grep "^\.kept\.")" ]' "$(cat "$sandbox/late.out")"
rm "$src/agents/zz-bad.md"; cp "$sandbox/models.keep" "$src/pi/models.json"; cp "$sandbox/zz.keep" "$src/skills/lead/zz.md"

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
bad; printf '\nRun this on Opus 5.\n' >> "$sandbox/bad/skills/lead/SKILL.md"
caught "a Claude model's display name" "$sandbox/bad" "Claude model name 'Opus' left"
bad; printf '\nThe `sonnet` alias.\n' >> "$sandbox/bad/skills/lead/SKILL.md"
caught "a backticked Claude model alias" "$sandbox/bad" "Claude model name"
bad; jq '.pi.skills = ["./x"]' "$syn/package.json" > "$sandbox/bad/package.json"
caught "a manifest that is not the built layout" "$sandbox/bad" "not the built layout"
bad; jq '.keywords = []' "$syn/package.json" > "$sandbox/bad/package.json"
caught "a manifest with no pi-package keyword" "$sandbox/bad" "no pi-package keyword"
bad; jq '.["pi-subagents"].agents = ["./x"]' "$syn/package.json" > "$sandbox/bad/package.json"
caught "a manifest whose seats are not the built layout" "$sandbox/bad" "not the built layout"
bad; echo 'not json' > "$sandbox/bad/package.json"
caught "an unreadable manifest" "$sandbox/bad" "/package.json: "
bad; mkdir "$sandbox/bad/hooks"
caught "a hooks directory" "$sandbox/bad" "kru-pi is hooks-free"
bad; mkdir "$sandbox/bad/extensions"
caught "an extensions directory" "$sandbox/bad" "kru-pi is hooks-free"
bad; jq '.pi.extensions = ["./x"]' "$syn/package.json" > "$sandbox/bad/package.json"
caught "extensions in the manifest" "$sandbox/bad" "kru-pi is hooks-free"
bad; printf '\nRun <plugin-root>/hooks/nope.sh.\n' >> "$sandbox/bad/agents/zz-reader.md"
caught "a plugin-root path the package does not ship" "$sandbox/bad" "<plugin-root>/hooks/nope.sh is not in the package"
bad; rm -r "$sandbox/bad/skills/zz-skill"
caught "a missing skill" "$sandbox/bad" "skills: built"
bad; edit "$sandbox/bad/skills/lead/SKILL.md" 't.replace("name: kru:lead\n", "name: lead\n", 1)'
caught "a skill not named kru:<folder>" "$sandbox/bad" "want kru:lead"
bad; edit "$sandbox/bad/skills/lead/SKILL.md" 're.sub(r"(?m)^description: .*", "description: " + "x" * 1100, t, count=1)'
caught "a description over Pi's limit" "$sandbox/bad" "description missing or over"
bad; edit "$sandbox/bad/skills/lead/SKILL.md" 're.sub(r"(?m)^description: .*\n", "", t, count=1)'
caught "a missing description" "$sandbox/bad" "description missing or over"
bad; edit "$sandbox/bad/skills/lead/SKILL.md" 't.replace("name: kru:lead\n", "name: kru:lead\nuser-invocable: false\n", 1)'
caught "user-invocable left on a skill" "$sandbox/bad" "Claude Code-only frontmatter left"
bad; edit "$sandbox/bad/skills/lead/SKILL.md" 't.replace("name: kru:lead\n", "name: kru:lead\nallowed-tools: Bash\n", 1)'
caught "allowed-tools left on a skill" "$sandbox/bad" "Claude Code-only frontmatter left"
bad; rm "$sandbox/bad/agents/zz-max.md"
caught "a missing seat" "$sandbox/bad" "seats: built"
bad; edit "$sandbox/bad/agents/zz-builder.md" 't.replace("package: kru\n", "package: x\n")'
caught "a seat outside the kru package" "$sandbox/bad" "not registered as"
bad; edit "$sandbox/bad/agents/zz-builder.md" 't.replace("name: zz-builder\n", "name: zz-other\n")'
caught "a seat named unlike its file" "$sandbox/bad" "not registered as"
bad; edit "$sandbox/bad/agents/zz-builder.md" 't.replace("package: kru\n", "package: kru\nmemory: local\n")'
caught "a Claude Code-only seat key" "$sandbox/bad" "Claude Code-only key 'memory' left"
for k in experimental effort; do
  bad; edit "$sandbox/bad/agents/zz-builder.md" "t.replace('package: kru\\n', 'package: kru\\n$k: x\\n')"
  caught "a seat key $k" "$sandbox/bad" "Claude Code-only key '$k' left"
done
bad; edit "$sandbox/bad/agents/zz-reader.md" 're.sub(r"(?m)^tools: .*", "tools: ", t)'
caught "an empty tools line" "$sandbox/bad" "must be Pi built-ins only"
bad; echo 'not json' > "$sandbox/bad/.kru-pi-build"
caught "an unreadable build marker, without a traceback" "$sandbox/bad" ".kru-pi-build: unreadable"
bad; printf '\n# bash "<plugin-root>/hooks/nope.sh"\n' >> "$sandbox/bad/scripts/kru-store.sh"
caught "a plugin-root path in a script the package does not ship" "$sandbox/bad" "scripts/kru-store.sh: <plugin-root>/hooks/nope.sh is not in the package"
bad; echo '{}' > "$sandbox/bad/.kru-pi-build"
caught "a build marker with no root, without a traceback" "$sandbox/bad" ".kru-pi-build: unreadable (KeyError"
bad; rm "$sandbox/bad/.kru-pi-build"
caught "a missing build marker" "$sandbox/bad" ".kru-pi-build: missing"
if [ "$(id -u)" != 0 ]; then
  bad; chmod 000 "$sandbox/bad/.kru-pi-build"
  caught "a build marker it may not read, without a traceback" "$sandbox/bad" ".kru-pi-build: unreadable (PermissionError"
  chmod 644 "$sandbox/bad/.kru-pi-build"
fi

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
try: s = json.load(open(p, encoding="utf-8-sig"))
except FileNotFoundError: s = {}
pk = s.setdefault("packages", [])
# Pi matches an npm package by name: remove drops every pin of it, install replaces one in place
def name(x):
    x = x if isinstance(x, str) else x["source"]
    if not x.startswith("npm:"):
        return x
    x = x[4:].strip()
    return "@" + x[1:].split("@")[0] if x.startswith("@") else x.split("@")[0]
if verb == "remove":
    s["packages"] = [x for x in pk if name(x) != name(src)]
else:
    # Pi stores a local path relative to the settings file
    new = src if src.startswith("npm:") else os.path.relpath(src, os.path.dirname(p))
    hit = [i for i, x in enumerate(pk) if src.startswith("npm:") and name(x) == name(src)]
    if hit:
        old = pk[hit[0]]
        pk[hit[0]] = new if isinstance(old, str) else {**old, "source": new}
    else:
        pk.append(new)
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
echo '{"defaultProvider":"openai-codex","defaultModel":"m","packages":["npm:pi-subagents-companion@1.2.0","npm:pi-subagents@0.80.0"]}' > "$agent/settings.json"
echo '{"parallel":{"timeoutMs":5},"agentOverrides":{"x":1}}' > "$agent/extensions/subagent/config.json"
chmod 644 "$agent/extensions/subagent/config.json"
rel_res=$(python3 -I -c 'import os, sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$res" "$agent")
# under umask 077 a fresh file would be 0600, so 0644 afterwards proves the existing mode was kept
(umask 077; inst --agent-dir "$agent" "$res") > "$sandbox/install.out" 2>&1
check "the installer replaces another pi-subagents pin, keeps a look-alike package and adds the kru package" 'jq -e --arg r "$rel_res" ".packages == [\"npm:pi-subagents-companion@1.2.0\", \"npm:pi-subagents@0.90.0\", \$r]" "$agent/settings.json" >/dev/null' "$(cat "$sandbox/install.out")"
check "the installer leaves the default provider and model alone" 'jq -e ".defaultProvider == \"openai-codex\" and .defaultModel == \"m\"" "$agent/settings.json" >/dev/null'
check "the installer merges dispatch caps of two and schedules off into the existing config" '
  jq -e ".parallel.concurrency == 2 and .parallel.timeoutMs == 5 and .agentOverrides.x == 1 and .globalConcurrencyLimit == 2 and .maxActiveAsyncRunsPerSession == 2 and .scheduledRuns.enabled == false" "$agent/extensions/subagent/config.json" >/dev/null \
  && [ "$(mode "$agent/extensions/subagent/config.json")" = 0o644 ]'
check "the installer never writes auth.json and reports the missing credential" '
  [ ! -e "$agent/auth.json" ] && grep -q "^vercel-ai-gateway: no credential.* or AI_GATEWAY_API_KEY is set" "$sandbox/install.out"'
: > "$STUB_LOG"
inst --agent-dir "$agent" "$res" >/dev/null 2>&1
rerun=$?
check "a rerun succeeds and installs nothing twice" '[ "$rerun" = 0 ] && ! grep -qE "install|remove" "$STUB_LOG"'
: > "$STUB_LOG"; cp "$agent/settings.json" "$sandbox/settings.before"
check "the installer refuses a tree build-pi.sh did not make, and touches nothing" '
  ! inst --agent-dir "$agent" "$sandbox/foreign" 2> "$sandbox/refuse.err" \
  && grep -q "is not a tree built by build-pi.sh" "$sandbox/refuse.err" \
  && [ ! -s "$STUB_LOG" ] && cmp -s "$agent/settings.json" "$sandbox/settings.before"'
check "the installer refuses a PI_BIN that is a directory" '
  ! PI_BIN="$sandbox" bash "$install" --agent-dir "$sandbox/agent-dir-pi" "$res" 2> "$sandbox/pidir.err" \
  && grep -q "no Pi CLI" "$sandbox/pidir.err" && [ ! -e "$sandbox/agent-dir-pi/settings.json" ]'
mkdir -p "$sandbox/dotfiles" "$sandbox/agent-link/extensions/subagent"
echo '{"keep":1}' > "$sandbox/dotfiles/config.json"
ln -s "$sandbox/dotfiles/config.json" "$sandbox/agent-link/extensions/subagent/config.json"
inst --agent-dir "$sandbox/agent-link" "$res" >/dev/null 2>&1
check "the installer writes through a symlinked config.json and keeps the link" '
  [ -L "$sandbox/agent-link/extensions/subagent/config.json" ] && jq -e ".keep == 1 and .globalConcurrencyLimit == 2" "$sandbox/dotfiles/config.json" >/dev/null'
: > "$STUB_LOG"
(cd "$sandbox" && inst --agent-dir agent-rel "$res" >/dev/null 2>&1 && : > "$STUB_LOG" && inst --agent-dir agent-rel "$res" >/dev/null 2>&1)
check "a rerun with a relative agent dir installs nothing twice" '[ -f "$sandbox/agent-rel/settings.json" ] && ! grep -qE "install|remove" "$STUB_LOG"'

unmergeable() {  # unmergeable <name> <file under the agent dir> <content> <message>: the install stops before Pi runs
  local a="$sandbox/agent-um" file=$2 msg=$4   # check evals with its own $1 and $2, so name them here
  rm -rf "$a"; mkdir -p "$a/extensions/subagent"; printf '%s' "$3" > "$a/$file"; cp "$a/$file" "$sandbox/um.before"
  : > "$STUB_LOG"
  inst --agent-dir "$a" "$res" > "$sandbox/um.out" 2>&1
  local rc=$?
  check "$1 stops the install before Pi changes anything" '
    [ "$rc" = 1 ] && grep -qF -- "$msg" "$sandbox/um.out" && ! grep -q Traceback "$sandbox/um.out" \
    && [ ! -s "$STUB_LOG" ] && cmp -s "$a/$file" "$sandbox/um.before"' "$(cat "$sandbox/um.out")"
}
unmergeable "a config.json that is not JSON" extensions/subagent/config.json '{"parallel": {},}' "not readable JSON"
unmergeable "a config.json that is not an object" extensions/subagent/config.json '[]' "not a JSON object"
unmergeable "a config.json whose parallel is not an object" extensions/subagent/config.json '{"parallel": null}' "parallel is not an object"
unmergeable "a settings.json that is not JSON" settings.json '{"defaultProvider":"x",' "not readable JSON"
unmergeable "a settings.json that is not an object" settings.json '[]' "not a JSON object"
unmergeable "a settings.json whose packages is not a list" settings.json '{"packages":{"npm:x":1}}' "packages is not a list"
unmergeable "a settings.json with a packages entry that is a list" settings.json '{"packages":["npm:pi-subagents@0.90.0",["oops"]]}' "a packages entry is neither"
unmergeable "a settings.json with a packages entry whose source is null" settings.json '{"packages":[{"source":null}]}' "a packages entry is neither"
unmergeable "a config.json whose scheduledRuns is not an object" extensions/subagent/config.json '{"scheduledRuns": true}' "scheduledRuns is not an object"
unmergeable "a config.json whose parallel is a list" extensions/subagent/config.json '{"parallel": []}' "parallel is not an object"
rm -rf "$sandbox/agent-dl"; mkdir -p "$sandbox/agent-dl/extensions/subagent"
ln -s "$sandbox/no-such-dir/config.json" "$sandbox/agent-dl/extensions/subagent/config.json"
: > "$STUB_LOG"
inst --agent-dir "$sandbox/agent-dl" "$res" > "$sandbox/dl.out" 2>&1; dlrc=$?
check "a dangling config.json symlink stops the install before Pi runs" '
  [ "$dlrc" = 1 ] && grep -q "does not exist" "$sandbox/dl.out" && [ ! -s "$STUB_LOG" ]' "$(cat "$sandbox/dl.out")"
rm -rf "$sandbox/agent-dls"; mkdir -p "$sandbox/agent-dls"
ln -s "$sandbox/no-such-dir/settings.json" "$sandbox/agent-dls/settings.json"
: > "$STUB_LOG"
inst --agent-dir "$sandbox/agent-dls" "$res" > "$sandbox/dls.out" 2>&1; dlsrc=$?
check "a dangling settings.json symlink stops the install before Pi runs" '
  [ "$dlsrc" = 1 ] && grep -q "settings.json: a symlink into a directory that does not exist" "$sandbox/dls.out" && [ ! -s "$STUB_LOG" ]' "$(cat "$sandbox/dls.out")"
# a dangling link to the extension's directory is followed, as a dotfiles checkout would want
rm -rf "$sandbox/agent-dd" "$sandbox/dd-target"; mkdir -p "$sandbox/agent-dd/extensions"
ln -s "$sandbox/dd-target/subagent" "$sandbox/agent-dd/extensions/subagent"
inst --agent-dir "$sandbox/agent-dd" "$res" > "$sandbox/dd.out" 2>&1; ddrc=$?
check "a dangling link to the extension directory gets the config written where it points" '
  [ "$ddrc" = 0 ] && jq -e ".globalConcurrencyLimit == 2" "$sandbox/dd-target/subagent/config.json" >/dev/null' "$(cat "$sandbox/dd.out")"
printf '\xef\xbb\xbf{"packages":["npm:pi-subagents@0.90.0"]}' > "$sandbox/bom.json"
rm -rf "$sandbox/agent-bom"; mkdir -p "$sandbox/agent-bom"; cp "$sandbox/bom.json" "$sandbox/agent-bom/settings.json"
: > "$STUB_LOG"
inst --agent-dir "$sandbox/agent-bom" "$res" > "$sandbox/bom.out" 2>&1; bomrc=$?
check "a settings.json with a byte order mark is read like Pi reads it" '
  [ "$bomrc" = 0 ] && ! grep -q "install npm:" "$STUB_LOG" && grep -q "pi-subagents 0.90.0: already installed" "$sandbox/bom.out"' "$(cat "$sandbox/bom.out")"
if [ "$(id -u)" != 0 ]; then
  # a config.json linked into a directory it may not write: stopped before Pi runs, settings untouched
  rm -rf "$sandbox/agent-ro" "$sandbox/ro"; mkdir -p "$sandbox/ro" "$sandbox/agent-ro/extensions/subagent"
  echo '{"parallel":{}}' > "$sandbox/ro/config.json"; chmod 555 "$sandbox/ro"
  ln -s "$sandbox/ro/config.json" "$sandbox/agent-ro/extensions/subagent/config.json"
  echo '{"packages":[]}' > "$sandbox/agent-ro/settings.json"
  : > "$STUB_LOG"
  inst --agent-dir "$sandbox/agent-ro" "$res" > "$sandbox/ro.out" 2>&1; rorc=$?
  check "a config.json it cannot write stops the install before Pi runs, in one line" '
    [ "$rorc" = 1 ] && grep -q "cannot write $sandbox/ro/config.json" "$sandbox/ro.out" && ! grep -q Traceback "$sandbox/ro.out" \
    && [ ! -s "$STUB_LOG" ] && jq -e ".packages == []" "$sandbox/agent-ro/settings.json" >/dev/null' "$(cat "$sandbox/ro.out")"
  chmod 755 "$sandbox/ro"
fi
if [ "$(id -u)" != 0 ]; then
  # settings.json in a directory it may not write: the limits are merged, then the install stops before Pi runs
  rm -rf "$sandbox/agent-rs"; mkdir -p "$sandbox/agent-rs/extensions/subagent"
  echo '{"packages":["npm:pi-subagents@0.80.0","npm:pi-subagents@0.90.0"]}' > "$sandbox/agent-rs/settings.json"
  cp "$sandbox/agent-rs/settings.json" "$sandbox/rs.before"; chmod 555 "$sandbox/agent-rs"
  : > "$STUB_LOG"
  inst --agent-dir "$sandbox/agent-rs" "$res" > "$sandbox/rs.out" 2>&1; rsrc=$?
  check "a settings.json it cannot rewrite stops the install before Pi runs and says the limits were written" '
    [ "$rsrc" = 1 ] && grep -qF "cannot write $sandbox/agent-rs/settings.json" "$sandbox/rs.out" \
    && grep -qF "; the dispatch limits were written; nothing else was installed" "$sandbox/rs.out" && ! grep -q Traceback "$sandbox/rs.out" \
    && [ ! -s "$STUB_LOG" ] && cmp -s "$sandbox/agent-rs/settings.json" "$sandbox/rs.before" \
    && jq -e ".globalConcurrencyLimit == 2" "$sandbox/agent-rs/extensions/subagent/config.json" >/dev/null' "$(cat "$sandbox/rs.out")"
  chmod 755 "$sandbox/agent-rs"
fi
printf '#!/bin/bash\necho "$*" >> "$STUB_LOG"\n' > "$sandbox/pi-lazy"; chmod +x "$sandbox/pi-lazy"
PI_BIN="$sandbox/pi-lazy" bash "$install" --agent-dir "$sandbox/agent-lazy" "$res" > "$sandbox/lazy.out" 2>&1; lzrc=$?
check "a Pi that says installed but saves nothing fails the install" '
  [ "$lzrc" = 1 ] && grep -q "Pi did not add npm:pi-subagents@0.90.0" "$sandbox/lazy.out"' "$(cat "$sandbox/lazy.out")"
sed 's/^  install|remove)/  install|remove) [ "$1" = install ] \&\& [ "${2#npm:}" = "$2" ] \&\& exit 0;/' "$stub" > "$sandbox/pi-npmonly"; chmod +x "$sandbox/pi-npmonly"
PI_BIN="$sandbox/pi-npmonly" bash "$install" --agent-dir "$sandbox/agent-npmonly" "$res" > "$sandbox/npmonly.out" 2>&1; nprc=$?
check "a Pi that saves the npm pin but not the kru package fails the install" '
  [ "$nprc" = 1 ] && grep -qF "Pi did not add $res" "$sandbox/npmonly.out"' "$(cat "$sandbox/npmonly.out")"
printf '#!/bin/bash\necho "$*" >> "$STUB_LOG"\nexit 3\n' > "$sandbox/pi-fail"; chmod +x "$sandbox/pi-fail"
PI_BIN="$sandbox/pi-fail" bash "$install" --agent-dir "$sandbox/agent-fail" "$res" > "$sandbox/fail.out" 2>&1; flrc=$?
check "a failing pi install exits 1 and names the package" '
  [ "$flrc" = 1 ] && grep -qF "pi install npm:pi-subagents@0.90.0 failed" "$sandbox/fail.out"' "$(cat "$sandbox/fail.out")"
# the stub, like Pi, removes every pin of a name at once, so a per-pin remove would lose them all
for pins in '"npm:pi-subagents"' '"npm:pi-subagents@0.80.0","npm:pi-subagents@0.90.0"' '"npm:pi-subagents@0.80.0","npm:pi-subagents"' '"npm:pi-subagents@0.90.0","npm:pi-subagents@0.80.0"'; do
  rm -rf "$sandbox/agent-pin"; mkdir -p "$sandbox/agent-pin"
  echo "{\"packages\":[$pins]}" > "$sandbox/agent-pin/settings.json"
  : > "$STUB_LOG"
  inst --agent-dir "$sandbox/agent-pin" "$res" > "$sandbox/pin.out" 2>&1; pinrc=$?
  check "the installer leaves one pi-subagents pin when settings list $pins" '
    [ "$pinrc" = 0 ] && ! grep -q " remove " "$STUB_LOG" \
    && jq -e "[.packages[] | select(startswith(\"npm:pi-subagents\"))] == [\"npm:pi-subagents@0.90.0\"] and (.packages | length) == 2" "$sandbox/agent-pin/settings.json" >/dev/null' "$(cat "$sandbox/pin.out" "$sandbox/agent-pin/settings.json")"
  case $pins in
    '"npm:pi-subagents@0.90.0"'*)
      check "a wanted pin listed first is kept without a download when settings list $pins" '! grep -q "install npm:" "$STUB_LOG"' ;;
    *) # Pi loads the first pin and keeps only its version on disk, so the wanted one is downloaded
      check "a first pin of another version is replaced by a download when settings list $pins" 'grep -q "install npm:pi-subagents@0.90.0" "$STUB_LOG"' ;;
  esac
  check "the installer reports dropped pins only when it drops one: $pins" '
    case $pins in *,*) grep -qx "pi-subagents: extra pins dropped" "$sandbox/pin.out" ;; *) ! grep -q "extra pins dropped" "$sandbox/pin.out" ;; esac' "$(cat "$sandbox/pin.out")"
done
pinlist() {  # pinlist <name> <packages json> <jq test on the result>
  rm -rf "$sandbox/agent-pl"; mkdir -p "$sandbox/agent-pl"
  echo "{\"packages\":$2}" > "$sandbox/agent-pl/settings.json"
  : > "$STUB_LOG"
  inst --agent-dir "$sandbox/agent-pl" "$res" > "$sandbox/pl.out" 2>&1; local rc=$? want=$3
  local rel; rel=$(python3 -I -c 'import os, sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$res" "$sandbox/agent-pl")
  check "$1" '[ "$rc" = 0 ] && jq -e --arg r "$rel" "$want" "$sandbox/agent-pl/settings.json" >/dev/null' "$(cat "$sandbox/pl.out" "$sandbox/agent-pl/settings.json")"
}
pinlist "two identical wanted pins become one" '["npm:pi-subagents@0.90.0","npm:pi-subagents@0.90.0"]' \
  '.packages == ["npm:pi-subagents@0.90.0", $r]'
pinlist "a look-alike package after an old pin is kept" '["npm:pi-subagents@0.80.0","npm:pi-subagents-companion@1.2.0"]' \
  '.packages == ["npm:pi-subagents@0.90.0", "npm:pi-subagents-companion@1.2.0", $r]'
pinlist "an old pin with a space after npm: is a pin, as Pi reads it" '["npm: pi-subagents@0.80.0","npm:pi-subagents@0.90.0"]' \
  '.packages == ["npm:pi-subagents@0.90.0", $r]'
pinlist "an old pin in object form keeps its filters and gets the new version" '[{"source":"npm:pi-subagents@0.80.0","skills":[]},"npm:pi-subagents@0.90.0"]' \
  '.packages == [{"source":"npm:pi-subagents@0.90.0","skills":[]}, $r]'
pinlist "a wanted pin in object form counts as installed" '[{"source":"npm:pi-subagents@0.90.0","skills":[]}]' \
  '.packages == [{"source":"npm:pi-subagents@0.90.0","skills":[]}, $r]'
check "a wanted pin in object form is not downloaded again" '! grep -q "install npm:" "$STUB_LOG"'
rm -rf "$sandbox/agent-cbom"; mkdir -p "$sandbox/agent-cbom/extensions/subagent"
printf '\xef\xbb\xbf{"keep":1}' > "$sandbox/agent-cbom/extensions/subagent/config.json"
inst --agent-dir "$sandbox/agent-cbom" "$res" > "$sandbox/cbom.out" 2>&1; cbrc=$?
check "a config.json with a byte order mark is merged" '
  [ "$cbrc" = 0 ] && jq -e ".keep == 1 and .globalConcurrencyLimit == 2" "$sandbox/agent-cbom/extensions/subagent/config.json" >/dev/null' "$(cat "$sandbox/cbom.out")"
# an exported CDPATH holding a dir of the same name would send a relative agent dir there
mkdir -p "$sandbox/cdp2/agrel" "$sandbox/cdp2/agent" "$sandbox/cwd1"
(cd "$sandbox/cwd1" && env -u PI_SUBAGENTS_VERSION -u AI_GATEWAY_API_KEY CDPATH="$sandbox/cdp2" PI_BIN="$stub" bash "$install" --agent-dir agrel "$res" >/dev/null 2>&1)
check "the installer takes a relative agent dir from where it was run, CDPATH exported" '
  [ -f "$sandbox/cwd1/agrel/settings.json" ] && [ ! -e "$sandbox/cdp2/agrel/settings.json" ]'

agent2="$sandbox/agent2"; mkdir -p "$agent2"
echo '{"vercel-ai-gateway":{}}' > "$agent2/auth.json"
inst --agent-dir "$agent2" "$res" > "$sandbox/install2.out" 2>&1
check "the installer sees a credential in auth.json" 'grep -q "^vercel-ai-gateway: credential configured" "$sandbox/install2.out"'
agent3="$sandbox/agent3"; mkdir -p "$agent3"
(umask 022; PI_BIN="$stub" PI_SUBAGENTS_VERSION=9.9.9 bash "$install" --agent-dir "$agent3" "$res" >/dev/null 2>&1)
check "PI_SUBAGENTS_VERSION picks the pinned version" 'jq -e ".packages[0] == \"npm:pi-subagents@9.9.9\"" "$agent3/settings.json" >/dev/null'
check "a new config.json follows the umask" '[ "$(mode "$agent3/extensions/subagent/config.json")" = 0o644 ]'
# a dummy key value: nothing reads it and no call is made
agent4="$sandbox/agent4"; mkdir -p "$agent4"
(umask 077; PI_BIN="$stub" AI_GATEWAY_API_KEY=dummy bash "$install" --agent-dir "$agent4" "$res" > "$sandbox/install4.out" 2>&1)
check "AI_GATEWAY_API_KEY counts as the gateway credential" 'grep -q "^vercel-ai-gateway: credential configured" "$sandbox/install4.out"'
check "a new config.json under umask 077 is private" '[ "$(mode "$agent4/extensions/subagent/config.json")" = 0o600 ]'
other="$sandbox/other"; cp -R "$res" "$other"
for f in "$other"/agents/*.md; do edit "$f" 're.sub(r"(?m)^model: [^/]*/", "model: other-provider/", t)'; done
agent5="$sandbox/agent5"; mkdir -p "$agent5"
PI_BIN="$stub" AI_GATEWAY_API_KEY=dummy bash "$install" --agent-dir "$agent5" "$other" > "$sandbox/install5.out" 2>&1
check "AI_GATEWAY_API_KEY does not count for another provider" '
  grep -q "^other-provider: no credential" "$sandbox/install5.out" && ! grep -q "AI_GATEWAY_API_KEY" "$sandbox/install5.out"' "$(cat "$sandbox/install5.out")"

# ---- probe-pi-models.sh, against a stub pi that fails one model ----------------------------------
pstub="$sandbox/pi-probe"
printf '#!/bin/bash\necho "$*" >> "$STUB_LOG"\ncase "$*" in *glm-5.3-flash*) echo "401 nope"; exit 1;; esac\necho OK\n' > "$pstub"
chmod +x "$pstub"
: > "$STUB_LOG"
# the failing model comes first, so a probe that kept only the last result would exit 0
PI_BIN="$pstub" bash "$probe" --agent-dir "$agent" zai/glm-5.3-flash zai/glm-5.3 > "$sandbox/probe.out" 2>&1
prc=$?
check "the probe exits 1 when a model fails and passes the agent dir and gateway model" '
  [ "$prc" = 1 ] && grep -q -- "--agent-dir $agent .*--model vercel-ai-gateway/zai/glm-5.3 " "$STUB_LOG" \
  && grep -q "zai/glm-5.3-flash .*rc=1" "$sandbox/probe.out"' "$(cat "$sandbox/probe.out")"
check "the probe exits 0 when every model answers" 'PI_BIN="$pstub" bash "$probe" zai/glm-5.3 >/dev/null 2>&1'
: > "$STUB_LOG"
PI_BIN="$pstub" bash "$probe" > "$sandbox/probe-all.out" 2>&1
check "with no models the probe sends one prompt to each roster model, with the user's extensions off" '
  [ "$(wc -l < "$sandbox/probe-all.out" | tr -d " ")" = "$(jq ".roster | length" "$root/pi/models.json")" ] \
  && for m in $(jq -r ".roster[]" "$root/pi/models.json"); do grep -q "^$m " "$sandbox/probe-all.out" || exit 1; done \
  && ! grep -v -- "--no-extensions --no-skills --no-context-files" "$STUB_LOG" | grep -q .' "$(cat "$sandbox/probe-all.out")"
: > "$STUB_LOG"
(cd "$sandbox" && PI_BIN=./pi-probe bash "$probe" --agent-dir agent zai/glm-5.3) > "$sandbox/probe-rel.out" 2>&1; prr=$?
check "the probe takes a relative PI_BIN and agent dir from where it was run" '
  [ "$prr" = 0 ] && grep -q -- "--agent-dir $agent " "$STUB_LOG"' "$(cat "$sandbox/probe-rel.out")"
: > "$STUB_LOG"
PI_BIN="$pstub" bash "$probe" --agent-dir "$sandbox/no-such-dir" zai/glm-5.3 >/dev/null 2>&1; pnd=$?
check "the probe rejects an agent dir that is not a directory and runs no Pi" '[ "$pnd" = 64 ] && [ ! -s "$STUB_LOG" ]'
: > "$STUB_LOG"
(cd "$sandbox" && CDPATH="$sandbox/cdp2" PI_BIN="$pstub" bash "$probe" --agent-dir agent zai/glm-5.3 >/dev/null 2>&1)
check "the probe takes a relative agent dir from where it was run, CDPATH exported" 'grep -q -- "--agent-dir $agent " "$STUB_LOG"'
check "the probe rejects --agent-dir without a path and unknown flags" '
  PI_BIN="$pstub" bash "$probe" --agent-dir >/dev/null 2>&1; a=$?
  PI_BIN="$pstub" bash "$probe" --bogus >/dev/null 2>&1; b=$?
  [ "$a" = 64 ] && [ "$b" = 64 ]'

echo "build-pi tests: $pass passed, $fail failed"
[ "$fail" = 0 ]

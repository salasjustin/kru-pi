#!/bin/bash
# installs kru into a Pi agent dir: the pi-subagents extension that runs the seats, and the kru
# package built by build-pi.sh. Pi has no subagents of its own, so this is what makes kru's seats
# dispatchable.
#   install-pi.sh [--agent-dir <dir>] <package-dir>
#     --agent-dir   the Pi config dir (default: $PI_CODING_AGENT_DIR, else ~/.pi/agent)
#     package-dir   a tree built by build-pi.sh (ideally with --root <package-dir>); installed in place
# what it changes, and nothing else:
#   - settings.json `packages`: adds npm:pi-subagents@<PI_SUBAGENTS_VERSION> and <package-dir>
#     through `pi install`, after dropping any extra pi-subagents pin. defaultProvider,
#     defaultModel and every other key stay as they are
#   - extensions/subagent/config.json: merges the dispatch limits below into what is there
# it never writes auth.json. it reports whether the seats' provider (vercel-ai-gateway, read from the
# built seats) has a credential (an auth.json entry or AI_GATEWAY_API_KEY) and exits 0 either way.
# env: PI_BIN (default: `pi` on PATH) · PI_SUBAGENTS_VERSION (default below)
# exit: 0 done · 1 a step failed · 64 bad arguments.
set -euo pipefail
unset CDPATH                          # an exported CDPATH makes cd print, and $(cd …) capture it
PI_SUBAGENTS_VERSION=${PI_SUBAGENTS_VERSION:-0.90.0}
agent_dir=${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}
usage() { sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//' >&"${1:-1}"; }
while [ $# -gt 0 ]; do
  case $1 in
    --agent-dir) [ $# -ge 2 ] || { usage 2; exit 64; }; agent_dir=$2; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    -*) usage 2; exit 64 ;;
    *) break ;;
  esac
done
[ $# -eq 1 ] || { usage 2; exit 64; }
pkg=$(cd "$1" && pwd) || exit 64
[ -f "$pkg/.kru-pi-build" ] && [ -f "$pkg/package.json" ] || {
  echo "install-pi: $pkg is not a tree built by build-pi.sh" >&2; exit 1; }
# a bare name is looked up on PATH, a path is taken as is; a directory is never a Pi CLI
pi=$(command -v -- "${PI_BIN:-pi}" || true)
[ -n "$pi" ] && [ -f "$pi" ] && [ -x "$pi" ] || {
  echo "install-pi: no Pi CLI at ${PI_BIN:-pi} (set PI_BIN or put pi on PATH)" >&2; exit 1; }
# absolute, so the stored relative package path resolves the same way Pi resolves it
mkdir -p -- "$agent_dir"
agent_dir=$(cd -- "$agent_dir" && pwd)
cfg="$agent_dir/extensions/subagent/config.json"
# a settings.json or config.json this script cannot merge into stops the install before Pi changes
# anything: Pi itself only warns about a broken settings.json, says Installed and saves nothing.
# utf-8-sig everywhere: Pi accepts a settings file that starts with a byte order mark
python3 -I - "$agent_dir/settings.json" "$cfg" <<'PY' || exit 1
import json, os, sys
def stop(path, why):
    sys.exit(f"install-pi: {path}: {why}; fix or remove it. nothing was installed")
for path, objects in ((sys.argv[1], ()), (sys.argv[2], ("parallel", "scheduledRuns"))):
    if os.path.islink(path) and not os.path.isdir(os.path.dirname(os.path.realpath(path))):
        stop(path, "a symlink into a directory that does not exist")
    try:
        c = json.load(open(path, encoding="utf-8-sig"))
    except FileNotFoundError:
        continue
    except (OSError, ValueError) as e:
        stop(path, f"not readable JSON ({e})")
    if not isinstance(c, dict):
        stop(path, "not a JSON object")
    pk = c.get("packages", [])
    if not isinstance(pk, list):
        stop(path, "packages is not a list")
    if not all(isinstance(p, str) or isinstance(p, dict) and isinstance(p.get("source"), str) for p in pk):
        stop(path, "a packages entry is neither a source string nor an object with one")
    for k in objects:
        if k in c and not isinstance(c[k], dict):
            stop(path, f"{k} is not an object")
PY

# write_json <file> <what a failure leaves> [<done line>]: writes stdin into <file> in place, through
# a symlink to the file it points at, keeping its mode or taking the umask for a new file; no input
# writes nothing. a write it cannot make stops in one line
# (the script goes in -c: stdin carries the new content)
IFS= read -r -d '' write_py <<'PY' || true
import json, os, sys, tempfile
path, what = os.path.realpath(sys.argv[1]), sys.argv[2]
data = sys.stdin.read()
if not data:
    sys.exit(0)                         # nothing to change
try:
    os.makedirs(os.path.dirname(path), exist_ok=True)
    try:
        mode = os.stat(path).st_mode & 0o777
    except FileNotFoundError:
        um = os.umask(0); os.umask(um)
        mode = 0o666 & ~um
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path))
    with os.fdopen(fd, "w") as f:
        f.write(data)
    os.chmod(tmp, mode)
    os.replace(tmp, path)
except OSError as e:
    sys.exit(f"install-pi: cannot write {path} ({e}); {what}")
if len(sys.argv) > 3:
    print(sys.argv[3])
PY
write_json() { python3 -I -c "$write_py" "$@"; }

# dispatch limits: at most two seats at once, and no schedules (timed work belongs to the host).
# merged before any Pi call, so a config it cannot write stops the install with Pi untouched
python3 -I - "$cfg" <<'PY' | write_json "$cfg" "nothing was installed" || exit 1
import json, os, sys
try:
    cfg = json.load(open(os.path.realpath(sys.argv[1]), encoding="utf-8-sig"))
except FileNotFoundError:
    cfg = {}
cfg.setdefault("parallel", {})
cfg["parallel"]["concurrency"] = 2
cfg["globalConcurrencyLimit"] = 2
cfg["maxActiveAsyncRunsPerSession"] = 2
cfg.setdefault("scheduledRuns", {})["enabled"] = False
print(json.dumps(cfg, indent=2))
PY
echo "pi-subagents limits: 2 parallel, 2 active async runs, schedules off ($cfg)"

# the package list as Pi resolves it, so a rerun installs nothing twice
listed() { python3 -I - "$agent_dir/settings.json" "$1" <<'PY'
import json, os, sys
try:
    s = json.load(open(sys.argv[1], encoding="utf-8-sig"))
except FileNotFoundError:
    sys.exit(1)
want, base = sys.argv[2], os.path.dirname(sys.argv[1])
for p in s.get("packages", []):
    src = p if isinstance(p, str) else p["source"]
    # Pi stores a local path relative to the settings file
    if not src.startswith(("npm:", "git:", "http")) and src:
        src = os.path.normpath(os.path.join(base, os.path.expanduser(src)))
    if src == want:
        sys.exit(0)
sys.exit(1)
PY
}

sub="npm:pi-subagents@$PI_SUBAGENTS_VERSION"
# Pi matches packages by name: `pi remove` of one pi-subagents pin removes them all. with several
# pins Pi loads the first and keeps only that version on disk, so the first is kept and the rest
# dropped here; `pi install` of the wanted pin then replaces it in place whenever it differs, a
# newer one included: the seats are built for this version
python3 -I - "$agent_dir/settings.json" <<'PY' | write_json "$agent_dir/settings.json" \
  "the dispatch limits were written; nothing else was installed" "pi-subagents: extra pins dropped" || exit 1
import json, os, re, sys
try:
    s = json.load(open(os.path.realpath(sys.argv[1]), encoding="utf-8-sig"))
except FileNotFoundError:
    sys.exit(0)
def name(p):  # the npm name the way Pi parses it: `npm:` then a trimmed spec, version after the last @
    x = p if isinstance(p, str) else p["source"]
    m = re.match(r"^(@?[^@]+(?:/[^@]+)?)(?:@(.+))?$", x[4:].strip()) if x.startswith("npm:") else None
    return m and m.group(1)
pins = [p for p in s.get("packages", []) if name(p) == "pi-subagents"]
if len(pins) < 2:
    sys.exit(0)
s["packages"] = [p for p in s["packages"] if name(p) != "pi-subagents" or p is pins[0]]
print(json.dumps(s, indent=2))
PY
# Pi can report Installed without saving settings.json, so each install is read back
add() {
  if listed "$1"; then echo "$2: already installed"; return; fi
  "$pi" --agent-dir "$agent_dir" install "$1" || { echo "install-pi: pi install $1 failed" >&2; exit 1; }
  listed "$1" || { echo "install-pi: Pi did not add $1 to $agent_dir/settings.json" >&2; exit 1; }
}
add "$sub" "pi-subagents $PI_SUBAGENTS_VERSION"
add "$pkg" "kru package at $pkg"

# the seats' provider, read from the built seats so it follows pi/models.json
provider=$(sed -n 's#^model: \([^/]*\)/.*#\1#p' "$pkg"/agents/*.md | sort -u | head -1)
env_key=
[ "$provider" = vercel-ai-gateway ] && env_key=${AI_GATEWAY_API_KEY:-}
if [ -n "$env_key" ] || python3 -I - "$agent_dir/auth.json" "$provider" <<'PY'
import json, sys
try: sys.exit(0 if sys.argv[2] in json.load(open(sys.argv[1])) else 1)
except (FileNotFoundError, ValueError): sys.exit(1)
PY
then echo "$provider: credential configured"
else
  hint=
  [ "$provider" = vercel-ai-gateway ] && hint=" or AI_GATEWAY_API_KEY is set where Pi runs"
  echo "$provider: no credential; seats will fail until auth.json has a $provider entry$hint"
fi
echo "installed kru $(tr -d '[:space:]' < "$pkg/VERSION") into $agent_dir"

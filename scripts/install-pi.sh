#!/bin/bash
# installs kru into a Pi agent dir: the pi-subagents extension that runs the seats, and the kru
# package built by build-pi.sh. Pi has no subagents of its own, so this is what makes kru's seats
# dispatchable.
#   install-pi.sh [--agent-dir <dir>] <package-dir>
#     --agent-dir   the Pi config dir (default: $PI_CODING_AGENT_DIR, else ~/.pi/agent)
#     package-dir   a tree built by build-pi.sh (ideally with --root <package-dir>); installed in place
# what it changes, and nothing else:
#   - settings.json `packages`: adds npm:pi-subagents@<PI_SUBAGENTS_VERSION> and <package-dir>
#     through `pi install`. defaultProvider, defaultModel and every other key stay as they are
#   - extensions/subagent/config.json: merges the dispatch limits below into what is there
# it never writes auth.json. it reports whether the seats' provider (vercel-ai-gateway, read from the
# built seats) has a credential (an auth.json entry or AI_GATEWAY_API_KEY) and exits 0 either way.
# env: PI_BIN (default: `pi` on PATH) · PI_SUBAGENTS_VERSION (default below)
# exit: 0 done · 1 a step failed · 64 bad arguments.
set -euo pipefail
unset CDPATH                          # an exported CDPATH makes cd print, and $(cd …) capture it
PI_SUBAGENTS_VERSION=${PI_SUBAGENTS_VERSION:-0.90.0}
agent_dir=${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}
usage() { sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//' >&"${1:-1}"; }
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
# anything: Pi itself only warns about a broken settings.json, says Installed and saves nothing
python3 -I - "$agent_dir/settings.json" "$cfg" <<'PY' || exit 1
import json, os, sys
def stop(path, why):
    sys.exit(f"install-pi: {path}: {why}; fix or remove it. nothing was installed")
for path, objects in ((sys.argv[1], ()), (sys.argv[2], ("parallel", "scheduledRuns"))):
    if os.path.islink(path) and not os.path.isdir(os.path.dirname(os.path.realpath(path))):
        stop(path, "a symlink into a directory that does not exist")
    try:
        c = json.load(open(path))
    except FileNotFoundError:
        continue
    except (OSError, ValueError) as e:
        stop(path, f"not readable JSON ({e})")
    if not isinstance(c, dict):
        stop(path, "not a JSON object")
    if not isinstance(c.get("packages", []), list):
        stop(path, "packages is not a list")
    for k in objects:
        if k in c and not isinstance(c[k], dict):
            stop(path, f"{k} is not an object")
PY

# the package list as Pi resolves it, so a rerun installs nothing twice
listed() { python3 -I - "$agent_dir/settings.json" "$1" <<'PY'
import json, os, sys
try:
    s = json.load(open(sys.argv[1]))
except FileNotFoundError:
    sys.exit(1)
want, base = sys.argv[2], os.path.dirname(sys.argv[1])
for p in s.get("packages", []):
    src = p if isinstance(p, str) else p.get("source", "")
    # Pi stores a local path relative to the settings file
    if not src.startswith(("npm:", "git:", "http")) and src:
        src = os.path.normpath(os.path.join(base, os.path.expanduser(src)))
    if src == want:
        sys.exit(0)
sys.exit(1)
PY
}

sub="npm:pi-subagents@$PI_SUBAGENTS_VERSION"
# any other pi-subagents pin would load twice; remove it, even when the wanted pin is already there
old=$(python3 -I - "$agent_dir/settings.json" "$sub" <<'PY'
import json, sys
try: s = json.load(open(sys.argv[1]))
except FileNotFoundError: sys.exit(0)
for p in s.get("packages", []):
    src = p if isinstance(p, str) else p.get("source", "")
    if (src == "npm:pi-subagents" or src.startswith("npm:pi-subagents@")) and src != sys.argv[2]: print(src)
PY
)
for o in $old; do "$pi" --agent-dir "$agent_dir" remove "$o"; done
# Pi can report Installed without saving settings.json, so each install is read back
add() {
  if listed "$1"; then echo "$2: already installed"; return; fi
  "$pi" --agent-dir "$agent_dir" install "$1"
  listed "$1" || { echo "install-pi: Pi did not add $1 to $agent_dir/settings.json" >&2; exit 1; }
}
add "$sub" "pi-subagents $PI_SUBAGENTS_VERSION"
add "$pkg" "kru package at $pkg"

# dispatch limits: at most two seats at once, and no schedules (timed work belongs to the host)
mkdir -p "$(dirname "$cfg")"
python3 -I - "$cfg" <<'PY'
import json, os, sys, tempfile
# follow a symlinked config (a dotfiles checkout) and write the file it points at
path = os.path.realpath(sys.argv[1])
try:
    cfg = json.load(open(path))
    mode = os.stat(path).st_mode & 0o777
except FileNotFoundError:
    um = os.umask(0); os.umask(um)
    cfg, mode = {}, 0o666 & ~um
cfg.setdefault("parallel", {})
cfg["parallel"]["concurrency"] = 2
cfg["globalConcurrencyLimit"] = 2
cfg["maxActiveAsyncRunsPerSession"] = 2
cfg.setdefault("scheduledRuns", {})["enabled"] = False
fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path))
with os.fdopen(fd, "w") as f:
    json.dump(cfg, f, indent=2); f.write("\n")
os.chmod(tmp, mode)
os.replace(tmp, path)
print(f"pi-subagents limits: 2 parallel, 2 active async runs, schedules off ({path})")
PY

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

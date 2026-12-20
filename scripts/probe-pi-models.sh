#!/bin/bash
# probe-pi-models.sh: send one tiny prompt to every model in pi/models.json's roster through the Pi
# CLI and print one line per model: id, exit status, seconds, and the first line of the reply or error.
#   probe-pi-models.sh [--agent-dir <dir>] [model ...]   no models = the whole roster
# PI_BIN names the Pi binary (default `pi` on PATH). The agent dir must hold a vercel-ai-gateway
# credential; this script never reads, writes or prints one. exit: 0 every model answered, 1 any failed,
# 64 bad arguments.
set -u
here=$(cd "$(dirname "$0")" && pwd)
root=$(dirname "$here")
pi=${PI_BIN:-pi}
agent=()
if [ "${1:-}" = --agent-dir ]; then
  [ -n "${2:-}" ] || { echo "probe-pi-models.sh: --agent-dir needs a path" >&2; exit 64; }
  agent=(--agent-dir "$2"); shift 2
fi
command -v "$pi" >/dev/null || { echo "probe-pi-models.sh: no Pi binary ($pi)" >&2; exit 1; }
provider=$(jq -r .provider "$root/pi/models.json")
if [ $# -gt 0 ]; then models=("$@"); else mapfile -t models < <(jq -r '.roster[]' "$root/pi/models.json"); fi

failed=0
for m in "${models[@]}"; do
  start=$(date +%s)
  reply=$(cd "$(mktemp -d)" && PI_SKIP_VERSION_CHECK=1 timeout 180 "$pi" "${agent[@]}" --no-session \
    --no-extensions --no-skills --no-context-files --model "$provider/$m" \
    -p "Reply with the single word OK." 2>&1)
  rc=$?
  line=$(printf '%s\n' "$reply" | grep -v '^\s*$' | head -1 | cut -c1-140)
  [ $rc = 0 ] || failed=1
  printf '%-36s rc=%s %3ss  %s\n' "$m" "$rc" "$(( $(date +%s) - start ))" "$line"
done
exit $failed

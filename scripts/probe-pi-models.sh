#!/bin/bash
# probe-pi-models.sh: send one tiny prompt to every model in pi/models.json's roster through the Pi
# CLI and print one line per model: id, exit status, seconds, and the first line of the reply or error.
#   probe-pi-models.sh [--agent-dir <dir>] [model ...]   no models = the whole roster; -h, --help
# PI_BIN names the Pi binary (default `pi` on PATH). The agent dir must hold a vercel-ai-gateway
# credential; this script never reads, writes or prints one. needs jq. exit: 0 every model answered,
# 1 any failed or nothing to probe, 64 bad arguments.
set -u
unset CDPATH                          # an exported CDPATH makes cd print, and $(cd …) capture it
here=$(cd "$(dirname "$0")" && pwd)
root=$(dirname "$here")
pi=${PI_BIN:-pi}
agent=()
usage() { sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//' >&"${1:-1}"; }
case ${1:-} in
  -h|--help) usage; exit 0 ;;
  --agent-dir)
    [ -n "${2:-}" ] || { echo "probe-pi-models.sh: --agent-dir needs a path" >&2; exit 64; }
    [ -d "$2" ] || { echo "probe-pi-models.sh: --agent-dir $2 is not a directory" >&2; exit 64; }
    # absolute: each probe runs Pi from a temp dir
    agent=(--agent-dir "$(cd -- "$2" && pwd)"); shift 2 ;;
esac
for m in "$@"; do
  case $m in -*) echo "probe-pi-models.sh: unknown option $m" >&2; usage 2; exit 64 ;; esac
done
pi=$(command -v -- "$pi") || { echo "probe-pi-models.sh: no Pi binary (${PI_BIN:-pi})" >&2; exit 1; }
case $pi in /*) ;; *) pi=$PWD/$pi ;; esac   # a relative PI_BIN, made absolute for the temp dir
command -v jq >/dev/null || { echo "probe-pi-models.sh: needs jq" >&2; exit 1; }
provider=$(jq -er .provider "$root/pi/models.json") || { echo "probe-pi-models.sh: pi/models.json has no provider" >&2; exit 1; }
models=("$@")
if [ $# -eq 0 ]; then
  while IFS= read -r m; do models+=("$m"); done < <(jq -r '.roster[]' "$root/pi/models.json")
fi
[ "${#models[@]}" -gt 0 ] || { echo "probe-pi-models.sh: no models to probe" >&2; exit 1; }

limit=
command -v timeout >/dev/null && limit="timeout 180"   # GNU coreutils; macOS runs without a limit
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failed=0
for m in "${models[@]}"; do
  start=$(date +%s)
  reply=$(cd "$work" && PI_SKIP_VERSION_CHECK=1 $limit "$pi" ${agent[@]+"${agent[@]}"} --no-session \
    --no-extensions --no-skills --no-context-files --model "$provider/$m" \
    -p "Reply with the single word OK." 2>&1)
  rc=$?
  line=$(printf '%s\n' "$reply" | grep -v '^\s*$' | head -1 | cut -c1-140)
  [ $rc = 0 ] || failed=1
  printf '%-36s rc=%s %3ss  %s\n' "$m" "$rc" "$(( $(date +%s) - start ))" "$line"
done
exit $failed

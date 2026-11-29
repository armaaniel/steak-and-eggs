#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SECRETS="${SCRIPT_DIR}/secrets.txt"
RUN_ID="${RUN_ID:-$(uuidgen | tr '[:upper:]' '[:lower:]')}"
OUT="${SCRIPT_DIR}/runs/autoscale-${RUN_ID}"

mkdir -p "${OUT}"
echo "run_id: ${RUN_ID}"

if [ -n "${SAMPLE:-}" ]; then
  source "${SCRIPT_DIR}/sampler.sh"
  start_sampler "${OUT}/cpu.log"
fi

k6 inspect "${SCRIPT_DIR}/http_load_autoscale.js" > "${OUT}/options.json"

sleep $(( 60 - 10#$(date +%S) ))
START="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo "k6 start: ${START}"

K6_STATUS=0
caffeinate -i k6 run -e RUN_ID="${RUN_ID}" --secret-source=file="${SECRETS}" --log-output=file="${OUT}/k6.log" --summary-export="${OUT}/k6_summary.json" "${SCRIPT_DIR}/http_load_autoscale.js" || K6_STATUS=$?

END="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo "k6 end: ${END}"

if [ -n "${SAMPLE:-}" ]; then
  sleep "${SAMPLER_WARMUP}"
  stop_sampler
  ruby "${SCRIPT_DIR}/cpu_summary.rb" "${OUT}/cpu.log" || true
fi

"${SCRIPT_DIR}/autoscale_collect.sh" "${OUT}" "${START}" "${END}"

echo
echo "run_id: ${RUN_ID}"
echo "collect again in ~20 minutes for scale-in: k6/autoscale_collect.sh ${OUT} ${START} ${END}"
exit "${K6_STATUS}"

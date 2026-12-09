#!/usr/bin/env bash
# Post-deploy "bake" window: watches the alarms that indicate a bad release for N seconds.
# If any of them fires, the job fails and the workflow's rollback steps run.
#
# usage: check-alarms.sh <seconds> <alarm-name> [<alarm-name> ...]
set -euo pipefail

duration="${1:?duration in seconds required}"; shift
alarms=("$@")
deadline=$(( $(date +%s) + duration ))

echo "Baking for ${duration}s, watching: ${alarms[*]}"
while (( $(date +%s) < deadline )); do
  firing=$(aws cloudwatch describe-alarms --alarm-names "${alarms[@]}" --state-value ALARM \
    --query 'MetricAlarms[].AlarmName' --output text)
  if [[ -n "$firing" && "$firing" != "None" ]]; then
    echo "::error::Alarm(s) firing after deploy: ${firing}"
    exit 1
  fi
  sleep 20
done
echo "No alarms fired during the bake window"

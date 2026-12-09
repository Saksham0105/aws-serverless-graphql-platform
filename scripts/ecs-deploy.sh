#!/usr/bin/env bash
# Rolling ECS deploy of a new image.
#  1. Takes the LATEST task definition revision (Terraform owns its shape) and swaps
#     only the image and the APP_VERSION env var.
#  2. Registers it as a new revision and updates the service.
#  3. Waits for the rollout. If the ECS circuit breaker or the 5xx deployment alarm
#     rolls the service back, the script fails, so the workflow is red too.
#
# usage: ecs-deploy.sh <image-uri> <version>
# needs: SSM_ECS_CLUSTER SSM_ECS_SERVICE SSM_ECS_TASK_FAMILY SSM_ECS_CONTAINER_NAME
set -euo pipefail

IMAGE="${1:?image uri required}"
VERSION="${2:?version required}"
work=$(mktemp -d)

aws ecs describe-task-definition --task-definition "$SSM_ECS_TASK_FAMILY" \
  --query taskDefinition > "$work/current.json"

jq --arg img "$IMAGE" --arg ver "$VERSION" --arg c "$SSM_ECS_CONTAINER_NAME" '
  .containerDefinitions |= map(
    if .name == $c then
      .image = $img
      | .environment = ([.environment[]? | select(.name != "APP_VERSION")] + [{name: "APP_VERSION", value: $ver}])
    else . end)
  | {family, taskRoleArn, executionRoleArn, networkMode, containerDefinitions, volumes,
     placementConstraints, requiresCompatibilities, cpu, memory, runtimePlatform}
' "$work/current.json" > "$work/next.json"

new_td=$(aws ecs register-task-definition --cli-input-json "file://$work/next.json" \
  --query taskDefinition.taskDefinitionArn --output text)
echo "Registered ${new_td}"

aws ecs update-service --cluster "$SSM_ECS_CLUSTER" --service "$SSM_ECS_SERVICE" \
  --task-definition "$new_td" --query service.serviceName --output text >/dev/null

echo "Waiting for rollout (circuit breaker + alarm-based rollback are active)…"
for _ in $(seq 1 60); do
  read -r primary_td state < <(aws ecs describe-services --cluster "$SSM_ECS_CLUSTER" --services "$SSM_ECS_SERVICE" \
    --query "services[0].deployments[?status=='PRIMARY'] | [0].[taskDefinition, rolloutState]" --output text)

  if [[ "$primary_td" != "$new_td" ]]; then
    echo "::error::ECS rolled back to ${primary_td}"
    exit 1
  fi
  case "$state" in
    COMPLETED) echo "Rollout completed: ${new_td}"; exit 0 ;;
    FAILED)    echo "::error::Rollout FAILED for ${new_td}"; exit 1 ;;
    *)         echo "  rolloutState=${state}"; sleep 15 ;;
  esac
done

echo "::error::Timed out waiting for ECS rollout"
exit 1

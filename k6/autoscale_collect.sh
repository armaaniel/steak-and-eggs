#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT="$1"
START="$2"
END="$3"

CLUSTER=steakneggs
SERVICE=steakneggs
TARGET_GROUP=steakneggs-tg
DB=steakneggs-db
CACHE=steakneggs-redis

FROM="$(date -u -j -v-5M -f %Y-%m-%dT%H:%M:%SZ "${START}" +%Y-%m-%dT%H:%M:%SZ)"
TO="$(date -u -j -v+30M -f %Y-%m-%dT%H:%M:%SZ "${END}" +%Y-%m-%dT%H:%M:%SZ)"

mkdir -p "${OUT}"
jq -n --arg start "${START}" --arg end "${END}" --arg from "${FROM}" --arg to "${TO}" '{start: $start, end: $end, from: $from, to: $to}' > "${OUT}/window.json"

TG_ARN="$(aws elbv2 describe-target-groups --names "${TARGET_GROUP}" --query 'TargetGroups[0].TargetGroupArn' --output text)"
LB_ARN="$(aws elbv2 describe-target-groups --names "${TARGET_GROUP}" --query 'TargetGroups[0].LoadBalancerArns[0]' --output text)"
TG_DIMENSION="${TG_ARN##*:}"
LB_DIMENSION="${LB_ARN##*:loadbalancer/}"
CACHE_NODE="$(aws elasticache describe-replication-groups --replication-group-id "${CACHE}" --query 'ReplicationGroups[0].MemberClusters[0]' --output text)"

TARGET_DIMENSIONS="$(jq -nc --arg tg "${TG_DIMENSION}" --arg lb "${LB_DIMENSION}" '[{Name: "TargetGroup", Value: $tg}, {Name: "LoadBalancer", Value: $lb}]')"
LB_DIMENSIONS="$(jq -nc --arg lb "${LB_DIMENSION}" '[{Name: "LoadBalancer", Value: $lb}]')"
SERVICE_DIMENSIONS="$(jq -nc --arg cluster "${CLUSTER}" --arg service "${SERVICE}" '[{Name: "ClusterName", Value: $cluster}, {Name: "ServiceName", Value: $service}]')"
DB_DIMENSIONS="$(jq -nc --arg db "${DB}" '[{Name: "DBInstanceIdentifier", Value: $db}]')"
CACHE_DIMENSIONS="$(jq -nc --arg node "${CACHE_NODE}" '[{Name: "CacheClusterId", Value: $node}]')"
APP_DIMENSIONS="$(jq -nc --arg service "${SERVICE}" '[{Name: "ServiceName", Value: $service}]')"

query() {
  jq -n --arg id "$1" --arg namespace "$2" --arg name "$3" --arg stat "$4" --argjson dimensions "$5" --argjson period "${6:-60}" \
    '{Id: $id, MetricStat: {Metric: {Namespace: $namespace, MetricName: $name, Dimensions: $dimensions}, Period: $period, Stat: $stat}}'
}

{
  query healthy_min AWS/ApplicationELB HealthyHostCount Minimum "${TARGET_DIMENSIONS}"
  query healthy_max AWS/ApplicationELB HealthyHostCount Maximum "${TARGET_DIMENSIONS}"
  query unhealthy_max AWS/ApplicationELB UnHealthyHostCount Maximum "${TARGET_DIMENSIONS}"
  query requests AWS/ApplicationELB RequestCount Sum "${TARGET_DIMENSIONS}"
  query requests_per_target AWS/ApplicationELB RequestCountPerTarget Sum "${TARGET_DIMENSIONS}"
  query response_p50 AWS/ApplicationELB TargetResponseTime p50 "${TARGET_DIMENSIONS}"
  query response_p99 AWS/ApplicationELB TargetResponseTime p99 "${TARGET_DIMENSIONS}"
  query target_5xx AWS/ApplicationELB HTTPCode_Target_5XX_Count Sum "${TARGET_DIMENSIONS}"
  query elb_502 AWS/ApplicationELB HTTPCode_ELB_502_Count Sum "${LB_DIMENSIONS}"
  query elb_503 AWS/ApplicationELB HTTPCode_ELB_503_Count Sum "${LB_DIMENSIONS}"
  query elb_504 AWS/ApplicationELB HTTPCode_ELB_504_Count Sum "${LB_DIMENSIONS}"
  query cpu_avg AWS/ECS CPUUtilization Average "${SERVICE_DIMENSIONS}"
  query cpu_max AWS/ECS CPUUtilization Maximum "${SERVICE_DIMENSIONS}"
  query memory_max AWS/ECS MemoryUtilization Maximum "${SERVICE_DIMENSIONS}"
  query db_cpu AWS/RDS CPUUtilization Maximum "${DB_DIMENSIONS}"
  query db_credits AWS/RDS CPUCreditBalance Minimum "${DB_DIMENSIONS}"
  query db_write_iops AWS/RDS WriteIOPS Average "${DB_DIMENSIONS}"
  query db_connections AWS/RDS DatabaseConnections Maximum "${DB_DIMENSIONS}"
  query cache_cpu AWS/ElastiCache EngineCPUUtilization Maximum "${CACHE_DIMENSIONS}"
  query app_cpu_max Steakneggs CpuPercent Maximum "${APP_DIMENSIONS}"
  query app_cpu_10s Steakneggs CpuPercent Maximum "${APP_DIMENSIONS}" 10
} | jq -s . > "${OUT}/queries.json"

aws cloudwatch get-metric-data --metric-data-queries "file://${OUT}/queries.json" --start-time "${FROM}" --end-time "${TO}" --scan-by TimestampAscending > "${OUT}/metrics.json"

aws application-autoscaling describe-scaling-activities --service-namespace ecs --resource-id "service/${CLUSTER}/${SERVICE}" --include-not-scaled-activities > "${OUT}/scaling_activities.json"

aws ecs describe-services --cluster "${CLUSTER}" --services "${SERVICE}" --query 'services[0].events' > "${OUT}/service_events.json"

TASKS="$(
  {
    aws ecs list-tasks --cluster "${CLUSTER}" --service-name "${SERVICE}" --desired-status RUNNING
    aws ecs list-tasks --cluster "${CLUSTER}" --service-name "${SERVICE}" --desired-status STOPPED
  } | jq -r '.taskArns[]' | head -100
)"

[ -f "${OUT}/tasks.json" ] || echo '[]' > "${OUT}/tasks.json"

# a recollect adds to the tasks the first collect saw instead of replacing them, since ECS forgets stopped tasks after about an hour
if [ -n "${TASKS}" ]; then
  aws ecs describe-tasks --cluster "${CLUSTER}" --tasks ${TASKS} \
    --query 'tasks[].{task: taskArn, availabilityZone: availabilityZone, createdAt: createdAt, startedAt: startedAt, stoppingAt: stoppingAt, stoppedAt: stoppedAt, lastStatus: lastStatus, stopCode: stopCode, stoppedReason: stoppedReason}' \
    > "${OUT}/tasks_latest.json"
  jq -s 'add | group_by(.task) | map(last)' "${OUT}/tasks.json" "${OUT}/tasks_latest.json" > "${OUT}/tasks_merged.json"
  mv "${OUT}/tasks_merged.json" "${OUT}/tasks.json"
  rm "${OUT}/tasks_latest.json"
fi

ruby "${SCRIPT_DIR}/autoscale_summary.rb" "${OUT}"

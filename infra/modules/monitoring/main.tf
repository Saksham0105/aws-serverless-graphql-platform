###############################################################################
# Monitoring: one SNS topic for every alert, CloudWatch alarms on each tier,
# a single-pane dashboard and a cost budget.
#
# Alarm philosophy: alert on symptoms users feel (errors, latency, throttles) plus
# a small number of capacity signals (DB connections, CPU, storage) that predict them.
###############################################################################

locals {
  actions = [var.alerts_topic_arn]

  lambda_functions = {
    graphql       = "${var.lambda_service}-${var.stage}-graphql"
    subscriptions = "${var.lambda_service}-${var.stage}-subscriptions"
    migrate       = "${var.lambda_service}-${var.stage}-migrate"
    wsAuthorizer  = "${var.lambda_service}-${var.stage}-wsAuthorizer"
  }

  # name => alarm definition. Every alarm notifies both on ALARM and when it recovers (OK).
  alarms = merge(
    # ---------------- Lambda ----------------
    { for k, fn in local.lambda_functions : "lambda-${k}-errors" => {
      description = "Lambda ${fn} is throwing errors"
      namespace   = "AWS/Lambda", metric = "Errors", stat = "Sum", period = 300, periods = 1
      threshold   = 1, op = "GreaterThanOrEqualToThreshold", dims = { FunctionName = fn }
    } },
    { for k, fn in local.lambda_functions : "lambda-${k}-throttles" => {
      description = "Lambda ${fn} is being throttled (concurrency exhausted)"
      namespace   = "AWS/Lambda", metric = "Throttles", stat = "Sum", period = 300, periods = 1
      threshold   = 1, op = "GreaterThanOrEqualToThreshold", dims = { FunctionName = fn }
    } if k != "migrate" },
    {
      "lambda-graphql-duration-p95" = {
        description = "GraphQL Lambda p95 latency above 3 s"
        namespace   = "AWS/Lambda", metric = "Duration", stat = "p95", period = 300, periods = 2
        threshold   = 3000, op = "GreaterThanThreshold", dims = { FunctionName = local.lambda_functions.graphql }
      }
      "lambda-graphql-invocations-spike" = {
        description = "Unusual traffic: GraphQL invocations above the expected 5-minute volume"
        namespace   = "AWS/Lambda", metric = "Invocations", stat = "Sum", period = 300, periods = 1
        threshold   = var.invocation_spike_threshold, op = "GreaterThanThreshold", dims = { FunctionName = local.lambda_functions.graphql }
      }
      # ---------------- API Gateway ----------------
      "api-5xx" = {
        description = "HTTP API returning 5xx errors"
        namespace   = "AWS/ApiGateway", metric = "5xx", stat = "Sum", period = 300, periods = 1
        threshold   = 5, op = "GreaterThanOrEqualToThreshold", dims = { ApiId = var.http_api_id, Stage = "$default" }
      }
      "api-latency-p95" = {
        description = "HTTP API p95 latency above 3 s"
        namespace   = "AWS/ApiGateway", metric = "Latency", stat = "p95", period = 300, periods = 2
        threshold   = 3000, op = "GreaterThanThreshold", dims = { ApiId = var.http_api_id, Stage = "$default" }
      }
      # ---------------- ECS / ALB ----------------
      "ecs-cpu-high" = {
        description = "GraphQL server CPU above 85% (autoscaling may be at max)"
        namespace   = "AWS/ECS", metric = "CPUUtilization", stat = "Average", period = 300, periods = 2
        threshold   = 85, op = "GreaterThanThreshold", dims = { ClusterName = var.ecs_cluster_name, ServiceName = var.ecs_service_name }
      }
      "ecs-memory-high" = {
        description = "GraphQL server memory above 85%"
        namespace   = "AWS/ECS", metric = "MemoryUtilization", stat = "Average", period = 300, periods = 2
        threshold   = 85, op = "GreaterThanThreshold", dims = { ClusterName = var.ecs_cluster_name, ServiceName = var.ecs_service_name }
      }
      "ecs-unhealthy-targets" = {
        description = "Internal ALB has unhealthy GraphQL server targets"
        namespace   = "AWS/ApplicationELB", metric = "UnHealthyHostCount", stat = "Maximum", period = 60, periods = 3
        threshold   = 1, op = "GreaterThanOrEqualToThreshold", dims = { LoadBalancer = var.alb_arn_suffix, TargetGroup = var.target_group_arn_suffix }
      }
      "ecs-latency-p95" = {
        description = "GraphQL server p95 response time above 1 s"
        namespace   = "AWS/ApplicationELB", metric = "TargetResponseTime", stat = "p95", period = 300, periods = 2
        threshold   = 1, op = "GreaterThanThreshold", dims = { LoadBalancer = var.alb_arn_suffix, TargetGroup = var.target_group_arn_suffix }
      }
      # ---------------- RDS ----------------
      "rds-cpu-high" = {
        description = "RDS CPU above 80%"
        namespace   = "AWS/RDS", metric = "CPUUtilization", stat = "Average", period = 300, periods = 2
        threshold   = 80, op = "GreaterThanThreshold", dims = { DBInstanceIdentifier = var.db_instance_identifier }
      }
      "rds-connections-high" = {
        description = "RDS connections approaching max_connections (db.t4g.micro is about 80)"
        namespace   = "AWS/RDS", metric = "DatabaseConnections", stat = "Maximum", period = 300, periods = 1
        threshold   = var.db_connections_threshold, op = "GreaterThanThreshold", dims = { DBInstanceIdentifier = var.db_instance_identifier }
      }
      "rds-free-storage-low" = {
        description = "RDS free storage below 2 GiB"
        namespace   = "AWS/RDS", metric = "FreeStorageSpace", stat = "Minimum", period = 300, periods = 1
        threshold   = 2147483648, op = "LessThanThreshold", dims = { DBInstanceIdentifier = var.db_instance_identifier }
      }
      "rds-freeable-memory-low" = {
        description = "RDS freeable memory below 100 MiB"
        namespace   = "AWS/RDS", metric = "FreeableMemory", stat = "Minimum", period = 300, periods = 2
        threshold   = 104857600, op = "LessThanThreshold", dims = { DBInstanceIdentifier = var.db_instance_identifier }
      }
      "rds-proxy-client-connections-high" = {
        description = "RDS Proxy client connections unusually high"
        namespace   = "AWS/RDS", metric = "ClientConnections", stat = "Maximum", period = 300, periods = 1
        threshold   = 500, op = "GreaterThanThreshold", dims = { ProxyName = var.db_proxy_name }
      }
    },
    # ---------------- RDS read replica (only when one exists) ----------------
    { for k, v in {
      "rds-replica-lag-high" = {
        description = "Read replica more than 30 s behind the primary: users may read stale data"
        namespace   = "AWS/RDS", metric = "ReplicaLag", stat = "Maximum", period = 60, periods = 5
        threshold   = 30, op = "GreaterThanThreshold", dims = { DBInstanceIdentifier = var.db_replica_identifier }
      }
      "rds-replica-cpu-high" = {
        description = "Read replica CPU above 80%: resize it, or move to Aurora for replica auto scaling"
        namespace   = "AWS/RDS", metric = "CPUUtilization", stat = "Average", period = 300, periods = 2
        threshold   = 80, op = "GreaterThanThreshold", dims = { DBInstanceIdentifier = var.db_replica_identifier }
      }
    } : k => v if var.db_replica_identifier != null },
  )
}

resource "aws_cloudwatch_metric_alarm" "this" {
  for_each = local.alarms

  alarm_name          = "${var.name}-${each.key}"
  alarm_description   = each.value.description
  namespace           = each.value.namespace
  metric_name         = each.value.metric
  dimensions          = each.value.dims
  period              = each.value.period
  evaluation_periods  = each.value.periods
  threshold           = each.value.threshold
  comparison_operator = each.value.op
  statistic           = startswith(each.value.stat, "p") ? null : each.value.stat
  extended_statistic  = startswith(each.value.stat, "p") ? each.value.stat : null
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions
}

# ---------------------------------------------------------------------------
# Dashboard
# ---------------------------------------------------------------------------
locals {
  widget = { width = 8, height = 6 }
  dashboard_widgets = [
    { title = "Lambda invocations / errors / throttles", # one metric row per (function, metric); flatten() would also flatten the rows themselves
      metrics = [for p in setproduct(values(local.lambda_functions), ["Invocations", "Errors", "Throttles"]) :
    ["AWS/Lambda", p[1], "FunctionName", p[0]]], stat = "Sum" },
    { title = "GraphQL Lambda duration p95 (ms)", metrics = [["AWS/Lambda", "Duration", "FunctionName", local.lambda_functions.graphql]], stat = "p95" },
    { title = "Lambda concurrent executions", metrics = [["AWS/Lambda", "ConcurrentExecutions", "FunctionName", local.lambda_functions.graphql]], stat = "Maximum" },
    { title = "API Gateway requests / 4xx / 5xx", metrics = [
      ["AWS/ApiGateway", "Count", "ApiId", var.http_api_id, "Stage", "$default"],
      ["AWS/ApiGateway", "4xx", "ApiId", var.http_api_id, "Stage", "$default"],
      ["AWS/ApiGateway", "5xx", "ApiId", var.http_api_id, "Stage", "$default"],
    ], stat = "Sum" },
    { title = "ECS CPU / memory %", metrics = [
      ["AWS/ECS", "CPUUtilization", "ClusterName", var.ecs_cluster_name, "ServiceName", var.ecs_service_name],
      ["AWS/ECS", "MemoryUtilization", "ClusterName", var.ecs_cluster_name, "ServiceName", var.ecs_service_name],
    ], stat = "Average" },
    { title = "ECS running tasks", metrics = [["ECS/ContainerInsights", "RunningTaskCount", "ClusterName", var.ecs_cluster_name, "ServiceName", var.ecs_service_name]], stat = "Average" },
    { title = "Internal ALB requests / 5xx", metrics = [
      ["AWS/ApplicationELB", "RequestCount", "LoadBalancer", var.alb_arn_suffix],
      ["AWS/ApplicationELB", "HTTPCode_Target_5XX_Count", "LoadBalancer", var.alb_arn_suffix],
    ], stat = "Sum" },
    { title = "RDS CPU % / connections", metrics = [
      ["AWS/RDS", "CPUUtilization", "DBInstanceIdentifier", var.db_instance_identifier],
      ["AWS/RDS", "DatabaseConnections", "DBInstanceIdentifier", var.db_instance_identifier],
    ], stat = "Average" },
    { title = "RDS Proxy client vs DB connections", metrics = [
      ["AWS/RDS", "ClientConnections", "ProxyName", var.db_proxy_name],
      ["AWS/RDS", "DatabaseConnections", "ProxyName", var.db_proxy_name],
    ], stat = "Maximum" },
  ]
}

resource "aws_cloudwatch_dashboard" "this" {
  dashboard_name = var.name
  dashboard_body = jsonencode({
    widgets = [for i, w in local.dashboard_widgets : {
      type   = "metric"
      x      = (i % 3) * local.widget.width
      y      = floor(i / 3) * local.widget.height
      width  = local.widget.width
      height = local.widget.height
      properties = {
        title   = w.title
        region  = var.region
        stat    = w.stat
        period  = 60
        view    = "timeSeries"
        metrics = w.metrics
      }
    }]
  })
}

# ---------------------------------------------------------------------------
# Cost guardrail
# ---------------------------------------------------------------------------
resource "aws_budgets_budget" "monthly" {
  # A budget notification needs at least one subscriber.
  count        = var.monthly_budget_usd > 0 && length(var.alert_emails) > 0 ? 1 : 0
  name         = "${var.name}-monthly"
  budget_type  = "COST"
  limit_amount = tostring(var.monthly_budget_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  dynamic "notification" {
    for_each = { ACTUAL = 80, FORECASTED = 100 }
    content {
      comparison_operator        = "GREATER_THAN"
      threshold                  = notification.value
      threshold_type             = "PERCENTAGE"
      notification_type          = notification.key
      subscriber_email_addresses = var.alert_emails
    }
  }
}

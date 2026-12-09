variable "name" {
  type = string
}

variable "region" {
  type = string
}

variable "stage" {
  type = string
}

variable "lambda_service" {
  description = "Serverless service name (functions are named <service>-<stage>-<fn>)"
  type        = string
}

variable "alerts_topic_arn" {
  description = "SNS topic every alarm notifies"
  type        = string
}

variable "alert_emails" {
  description = "Recipients of budget notifications"
  type        = list(string)
}

variable "http_api_id" {
  type = string
}

variable "ecs_cluster_name" {
  type = string
}

variable "ecs_service_name" {
  type = string
}

variable "alb_arn_suffix" {
  type = string
}

variable "target_group_arn_suffix" {
  type = string
}

variable "db_instance_identifier" {
  type = string
}

variable "db_replica_identifier" {
  description = "Read replica identifier, or null when there is no replica"
  type        = string
  default     = null
}

variable "db_proxy_name" {
  type = string
}

variable "db_connections_threshold" {
  type    = number
  default = 60
}

variable "invocation_spike_threshold" {
  type    = number
  default = 5000
}

variable "monthly_budget_usd" {
  description = "0 disables the budget"
  type        = number
  default     = 50
}

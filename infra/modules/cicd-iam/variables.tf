variable "name" {
  type = string
}

variable "project" {
  description = "Project key used in SSM paths (/<project>/<stage>/...)"
  type        = string
}

variable "stage" {
  type = string
}

variable "region" {
  type = string
}

variable "github_repository" {
  description = "owner/repo allowed to assume the deploy role"
  type        = string
}

variable "create_oidc_provider" {
  description = "Set to false if the account already has the GitHub OIDC provider"
  type        = bool
  default     = true
}

variable "lambda_service" {
  type = string
}

variable "artifacts_bucket_arn" {
  type = string
}

variable "ecr_repository_arn" {
  type = string
}

variable "ecs_cluster_name" {
  type = string
}

variable "ecs_service_name" {
  type = string
}

variable "ecs_execution_role_arn" {
  type = string
}

variable "ecs_task_role_arn" {
  type = string
}

# CloudFront hosting: bucket + distribution. Amplify hosting: app ARN + branch.
variable "frontend_bucket_arn" {
  type    = string
  default = null
}

variable "cloudfront_distribution_arn" {
  type    = string
  default = null
}

variable "amplify_app_arn" {
  type    = string
  default = null
}

variable "amplify_branch" {
  type    = string
  default = "main"
}

variable "cognito_user_pool_arn" {
  type = string
}

variable "smoke_user_secret_arn" {
  type = string
}
variable "project" {
  type    = string
  default = "bitcot"
}

variable "stage" {
  type    = string
  default = "prod"
}

variable "region" {
  type    = string
  default = "ap-south-1"
}

variable "github_repository" {
  description = "GitHub repository (owner/name) allowed to deploy through OIDC"
  type        = string
}

variable "github_oidc_subject_prefix" {
  description = "Set when GitHub issues immutable OIDC subjects for the repo (sub_claim_prefix from GET /repos/{repo}/actions/oidc/customization/sub)"
  type        = string
  default     = null
}

variable "create_github_oidc_provider" {
  type    = bool
  default = true
}

variable "alert_emails" {
  description = "Who receives CloudWatch alarm and budget emails (each must confirm the SNS subscription)"
  type        = list(string)
}

variable "frontend_hosting" {
  description = "cloudfront (S3 + CloudFront, the default) or amplify (Amplify Hosting, for accounts where CloudFront is not enabled yet)"
  type        = string
  default     = "cloudfront"
}

variable "domain_name" {
  description = "Optional custom domain for CloudFront, e.g. bitcot.example.com"
  type        = string
  default     = ""
}

variable "allow_self_signup" {
  description = "Allow sign-up from the Cognito hosted page (false = admins create users)"
  type        = bool
  default     = true
}

variable "extra_auth_callback_urls" {
  description = "Additional OAuth redirect URLs, e.g. [\"http://localhost:5173/\"] for local development"
  type        = list(string)
  default     = []
}

variable "enable_waf" {
  type    = bool
  default = true
}

variable "db_instance_class" {
  type    = string
  default = "db.t4g.micro"
}

variable "db_multi_az" {
  type    = bool
  default = false
}

variable "db_create_read_replica" {
  description = "RDS rejects replicas of an instance with an RDS-managed master password; see docs/database.md#read-replica"
  type        = bool
  default     = false
}

variable "db_backup_retention_days" {
  type    = number
  default = 7
}

variable "ecs_min_capacity" {
  type    = number
  default = 2
}

variable "ecs_max_capacity" {
  type    = number
  default = 6
}

variable "single_nat_gateway" {
  type    = bool
  default = true
}

variable "protect_resources" {
  description = "Deletion protection on RDS/ALB/ECR. Set false only for a throw-away environment."
  type        = bool
  default     = true
}

variable "monthly_budget_usd" {
  type    = number
  default = 50
}

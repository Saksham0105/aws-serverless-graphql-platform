variable "name" {
  type = string
}

variable "region" {
  type = string
}

variable "vpc_id" {
  type = string
}

variable "private_subnet_ids" {
  type = list(string)
}

variable "alb_security_group_id" {
  type = string
}

variable "ecs_security_group_id" {
  type = string
}

variable "db_proxy_endpoint" {
  type = string
}

variable "db_proxy_resource_id" {
  type = string
}

variable "db_name" {
  type = string
}

variable "db_app_user" {
  type = string
}

variable "internal_token_secret_arn" {
  type = string
}

variable "alarm_topic_arn" {
  type    = string
  default = null
}

variable "image_tag" {
  description = "Image tag for the Terraform-managed revision. CI deploys newer revisions."
  type        = string
  default     = "bootstrap"
}

variable "cpu" {
  type    = number
  default = 256
}

variable "memory" {
  type    = number
  default = 512
}

variable "min_capacity" {
  description = "Minimum tasks (2 = one per AZ, so losing an AZ keeps the service up)"
  type        = number
  default     = 2
}

variable "max_capacity" {
  type    = number
  default = 6
}

variable "protect_resources" {
  description = "Enable deletion protection on the ALB and block deletion of non-empty ECR repositories"
  type        = bool
  default     = true
}

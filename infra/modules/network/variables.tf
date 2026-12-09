variable "name" {
  description = "Name prefix, e.g. bitcot-prod"
  type        = string
}

variable "region" {
  type = string
}

variable "cidr_block" {
  type    = string
  default = "10.20.0.0/16"
}

variable "single_nat_gateway" {
  description = "One shared NAT gateway (cheaper) instead of one per AZ (highly available)"
  type        = bool
  default     = true
}

variable "enable_interface_endpoints" {
  description = "Create interface endpoints for Secrets Manager, ECR and CloudWatch Logs"
  type        = bool
  default     = false
}

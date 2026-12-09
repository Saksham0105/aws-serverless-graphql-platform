variable "name" {
  type = string
}

variable "region" {
  type = string
}

variable "private_subnet_ids" {
  type = list(string)
}

variable "db_security_group_id" {
  type = string
}

variable "proxy_security_group_id" {
  type = string
}

variable "replica_security_group_id" {
  description = "Security group of the read replica (admits the Lambda security group only)"
  type        = string
}

variable "reader_username" {
  description = "SELECT-only role used on the read replica (created by the migrate Lambda)"
  type        = string
  default     = "app_reader"
}

variable "engine_version" {
  type    = string
  default = "16"
}

variable "instance_class" {
  type    = string
  default = "db.t4g.micro"
}

variable "db_name" {
  type    = string
  default = "bitcot"
}

variable "admin_username" {
  type    = string
  default = "dbadmin"
}

variable "app_username" {
  type    = string
  default = "app_user"
}

variable "max_allocated_storage" {
  description = "Upper bound for storage autoscaling (GiB)"
  type        = number
  default     = 100
}

variable "multi_az" {
  description = "Synchronous standby in a second AZ (doubles the instance cost)"
  type        = bool
  default     = false
}

variable "create_read_replica" {
  type    = bool
  default = false
}

variable "backup_retention_days" {
  type    = number
  default = 7
}

variable "enhanced_monitoring_interval" {
  description = "Seconds between OS metric samples (0 disables Enhanced Monitoring)"
  type        = number
  default     = 60
}

variable "deletion_protection" {
  description = "Protect the DB and keep a final snapshot. Disable only for throw-away environments."
  type        = bool
  default     = true
}

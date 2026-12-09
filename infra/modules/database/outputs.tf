output "instance_identifier" {
  value = aws_db_instance.this.identifier
}

output "replica_identifier" {
  value = try(aws_db_instance.replica[0].identifier, null)
}

output "replica_endpoint" {
  description = "Replica hostname, or null when no replica exists"
  value       = try(aws_db_instance.replica[0].address, null)
}

# The DbiResourceId (db-xxxx) is what rds-db:connect IAM policies reference for an instance.
output "replica_resource_id" {
  value = try(aws_db_instance.replica[0].resource_id, null)
}

output "reader_username" {
  value = var.reader_username
}

output "proxy_endpoint" {
  value = aws_db_proxy.this.endpoint
}

output "proxy_name" {
  value = aws_db_proxy.this.name
}

# The resource id (prx-xxxx) is what rds-db:connect IAM policies reference.
output "proxy_resource_id" {
  value = element(split(":", aws_db_proxy.this.arn), 6)
}

output "db_name" {
  value = aws_db_instance.this.db_name
}

output "admin_username" {
  value = aws_db_instance.this.username
}

output "app_username" {
  value = var.app_username
}

output "admin_secret_arn" {
  value = aws_db_instance.this.master_user_secret[0].secret_arn
}

output "app_user_secret_arn" {
  value = aws_secretsmanager_secret.app_user.arn
}

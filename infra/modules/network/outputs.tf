output "vpc_id" {
  value = aws_vpc.this.id
}

output "private_subnet_ids" {
  value = aws_subnet.private[*].id
}

output "public_subnet_ids" {
  value = aws_subnet.public[*].id
}

output "security_group_ids" {
  description = "Map of role => security group id (lambda, alb, ecs, db_proxy, db, db_replica, endpoints)"
  value       = local.sg_ids
}

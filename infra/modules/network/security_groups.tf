resource "aws_security_group" "lambda" {
  name        = "${var.name}-lambda"
  description = "GraphQL Lambda functions"
  vpc_id      = aws_vpc.this.id
}

resource "aws_security_group" "alb" {
  name        = "${var.name}-internal-alb"
  description = "Internal ALB in front of the private GraphQL server"
  vpc_id      = aws_vpc.this.id
}

resource "aws_security_group" "ecs" {
  name        = "${var.name}-ecs-tasks"
  description = "GraphQL server Fargate tasks"
  vpc_id      = aws_vpc.this.id
}

resource "aws_security_group" "db_proxy" {
  name        = "${var.name}-rds-proxy"
  description = "RDS Proxy"
  vpc_id      = aws_vpc.this.id
}

resource "aws_security_group" "db" {
  name        = "${var.name}-rds"
  description = "RDS PostgreSQL. Only the proxy may connect."
  vpc_id      = aws_vpc.this.id
}

resource "aws_security_group" "db_replica" {
  name        = "${var.name}-rds-replica"
  description = "RDS read replica. Only the Lambda functions may connect (read-only role, IAM auth)."
  vpc_id      = aws_vpc.this.id
}

resource "aws_security_group" "endpoints" {
  name        = "${var.name}-vpc-endpoints"
  description = "Interface VPC endpoints"
  vpc_id      = aws_vpc.this.id
}

locals {
  # Explicit allow-list. Each SG lists exactly what it may talk to, with no "allow all" egress
  # except HTTPS to AWS APIs (through the NAT or endpoints).
  rules = {
    # Lambda
    lambda_to_alb   = { sg = "lambda", dir = "egress", port = 80, peer_sg = "alb", cidr = null }
    lambda_to_proxy = { sg = "lambda", dir = "egress", port = 5432, peer_sg = "db_proxy", cidr = null }
    lambda_https    = { sg = "lambda", dir = "egress", port = 443, peer_sg = null, cidr = "0.0.0.0/0" }
    lambda_replica  = { sg = "lambda", dir = "egress", port = 5432, peer_sg = "db_replica", cidr = null }
    # Internal ALB
    alb_from_lambda = { sg = "alb", dir = "ingress", port = 80, peer_sg = "lambda", cidr = null }
    alb_to_ecs      = { sg = "alb", dir = "egress", port = 4000, peer_sg = "ecs", cidr = null }
    # ECS tasks
    ecs_from_alb = { sg = "ecs", dir = "ingress", port = 4000, peer_sg = "alb", cidr = null }
    ecs_to_proxy = { sg = "ecs", dir = "egress", port = 5432, peer_sg = "db_proxy", cidr = null }
    ecs_https    = { sg = "ecs", dir = "egress", port = 443, peer_sg = null, cidr = "0.0.0.0/0" }
    # RDS Proxy
    proxy_from_lambda = { sg = "db_proxy", dir = "ingress", port = 5432, peer_sg = "lambda", cidr = null }
    proxy_from_ecs    = { sg = "db_proxy", dir = "ingress", port = 5432, peer_sg = "ecs", cidr = null }
    proxy_to_db       = { sg = "db_proxy", dir = "egress", port = 5432, peer_sg = "db", cidr = null }
    # RDS
    db_from_proxy = { sg = "db", dir = "ingress", port = 5432, peer_sg = "db_proxy", cidr = null }
    # RDS read replica: reads only, straight from Lambda (RDS Proxy cannot target a non-Aurora replica)
    replica_from_lambda = { sg = "db_replica", dir = "ingress", port = 5432, peer_sg = "lambda", cidr = null }
    # Interface endpoints
    endpoints_from_vpc = { sg = "endpoints", dir = "ingress", port = 443, peer_sg = null, cidr = var.cidr_block }
  }

  sg_ids = {
    lambda     = aws_security_group.lambda.id
    alb        = aws_security_group.alb.id
    ecs        = aws_security_group.ecs.id
    db_proxy   = aws_security_group.db_proxy.id
    db         = aws_security_group.db.id
    db_replica = aws_security_group.db_replica.id
    endpoints  = aws_security_group.endpoints.id
  }
}

resource "aws_vpc_security_group_ingress_rule" "this" {
  for_each = { for k, r in local.rules : k => r if r.dir == "ingress" }

  security_group_id            = local.sg_ids[each.value.sg]
  description                  = each.key
  ip_protocol                  = "tcp"
  from_port                    = each.value.port
  to_port                      = each.value.port
  referenced_security_group_id = each.value.peer_sg == null ? null : local.sg_ids[each.value.peer_sg]
  cidr_ipv4                    = each.value.cidr
}

resource "aws_vpc_security_group_egress_rule" "this" {
  for_each = { for k, r in local.rules : k => r if r.dir == "egress" }

  security_group_id            = local.sg_ids[each.value.sg]
  description                  = each.key
  ip_protocol                  = "tcp"
  from_port                    = each.value.port
  to_port                      = each.value.port
  referenced_security_group_id = each.value.peer_sg == null ? null : local.sg_ids[each.value.peer_sg]
  cidr_ipv4                    = each.value.cidr
}

###############################################################################
# Database: RDS PostgreSQL in private subnets, fronted by RDS Proxy.
#
# Credentials model:
#   admin user : password generated and stored by RDS in Secrets Manager
#                (manage_master_user_password), rotated automatically every 7 days.
#                Used only by the migrate Lambda.
#   app_user   : DML-only role used by Lambda and ECS. Its password is in Secrets Manager
#                but only RDS Proxy and the migrate Lambda can read it.
#   app_reader : SELECT-only role with no password, used on the optional read replica
#                through IAM authentication.
#   Applications authenticate to the PROXY with short-lived IAM tokens: no
#   application ever holds a database password.
###############################################################################

resource "aws_db_subnet_group" "this" {
  name       = "${var.name}-db"
  subnet_ids = var.private_subnet_ids
}

resource "aws_db_parameter_group" "this" {
  name   = "${var.name}-pg16"
  family = "postgres16"

  parameter {
    name         = "rds.force_ssl" # reject any non-TLS connection
    value        = "1"
    apply_method = "pending-reboot" # how RDS reports it; avoids a diff on every plan
  }
  parameter {
    name  = "log_min_duration_statement" # log slow queries (>500 ms) to CloudWatch
    value = "500"
  }
  parameter {
    name  = "log_connections"
    value = "1"
  }
}

resource "aws_db_instance" "this" {
  identifier     = "${var.name}-postgres"
  engine         = "postgres"
  engine_version = var.engine_version
  instance_class = var.instance_class

  db_name                     = var.db_name
  username                    = var.admin_username
  manage_master_user_password = true

  # Storage autoscaling: starts small and grows automatically, with no downtime.
  allocated_storage     = 20
  max_allocated_storage = var.max_allocated_storage
  storage_type          = "gp3"
  storage_encrypted     = true

  multi_az               = var.multi_az
  db_subnet_group_name   = aws_db_subnet_group.this.name
  vpc_security_group_ids = [var.db_security_group_id]
  publicly_accessible    = false
  parameter_group_name   = aws_db_parameter_group.this.name
  ca_cert_identifier     = "rds-ca-rsa2048-g1"

  backup_retention_period    = var.backup_retention_days
  backup_window              = "20:00-21:00" # 01:30-02:30 IST
  maintenance_window         = "sun:21:30-sun:22:30"
  auto_minor_version_upgrade = true
  copy_tags_to_snapshot      = true

  enabled_cloudwatch_logs_exports = ["postgresql", "upgrade"]
  monitoring_interval             = var.enhanced_monitoring_interval
  monitoring_role_arn             = var.enhanced_monitoring_interval > 0 ? aws_iam_role.monitoring[0].arn : null

  deletion_protection       = var.deletion_protection
  skip_final_snapshot       = !var.deletion_protection
  final_snapshot_identifier = var.deletion_protection ? "${var.name}-postgres-final" : null
  apply_immediately         = !var.deletion_protection
}

# Read replica for read scaling. It is off by default and cost-gated.
# The graphql Lambda sends its queries here (as the SELECT-only `app_reader` role, IAM auth)
# and falls back to the primary if the replica is unavailable. Non-Aurora RDS has no replica
# auto scaling: capacity is added by enabling this replica or resizing it (Aurora is the
# upgrade path when reads need to scale automatically).
resource "aws_db_instance" "replica" {
  count                               = var.create_read_replica ? 1 : 0
  identifier                          = "${var.name}-postgres-replica"
  replicate_source_db                 = aws_db_instance.this.identifier
  instance_class                      = var.instance_class
  storage_encrypted                   = true
  max_allocated_storage               = var.max_allocated_storage
  vpc_security_group_ids              = [var.replica_security_group_id]
  parameter_group_name                = aws_db_parameter_group.this.name
  ca_cert_identifier                  = "rds-ca-rsa2048-g1"
  iam_database_authentication_enabled = true # app_reader logs in with IAM tokens only
  publicly_accessible                 = false
  auto_minor_version_upgrade          = true
  enabled_cloudwatch_logs_exports     = ["postgresql"]
  skip_final_snapshot                 = true
  monitoring_interval                 = var.enhanced_monitoring_interval
  monitoring_role_arn                 = var.enhanced_monitoring_interval > 0 ? aws_iam_role.monitoring[0].arn : null
}

resource "aws_iam_role" "monitoring" {
  count = var.enhanced_monitoring_interval > 0 ? 1 : 0
  name  = "${var.name}-rds-monitoring"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "monitoring.rds.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "monitoring" {
  count      = var.enhanced_monitoring_interval > 0 ? 1 : 0
  role       = aws_iam_role.monitoring[0].name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonRDSEnhancedMonitoringRole"
}

# ---------------------------------------------------------------------------
# Least-privilege application user (created in Postgres by the migrate Lambda)
# ---------------------------------------------------------------------------
resource "random_password" "app_user" {
  length           = 32
  special          = true
  override_special = "-_.~" # safe in connection strings and SQL literals
}

resource "aws_secretsmanager_secret" "app_user" {
  name                    = "${var.name}/db/app-user"
  description             = "Credentials of the DML-only Postgres role used through RDS Proxy"
  recovery_window_in_days = var.deletion_protection ? 30 : 0
}

resource "aws_secretsmanager_secret_version" "app_user" {
  secret_id     = aws_secretsmanager_secret.app_user.id
  secret_string = jsonencode({ username = var.app_username, password = random_password.app_user.result })
}

# ---------------------------------------------------------------------------
# RDS Proxy
# ---------------------------------------------------------------------------
resource "aws_iam_role" "proxy" {
  name = "${var.name}-rds-proxy"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "rds.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "proxy" {
  role = aws_iam_role.proxy.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "ReadDbCredentials"
        Effect   = "Allow"
        Action   = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"]
        Resource = [aws_db_instance.this.master_user_secret[0].secret_arn, aws_secretsmanager_secret.app_user.arn]
      },
      {
        Sid       = "DecryptViaSecretsManagerOnly"
        Effect    = "Allow"
        Action    = "kms:Decrypt"
        Resource  = "*"
        Condition = { StringEquals = { "kms:ViaService" = "secretsmanager.${var.region}.amazonaws.com" } }
      },
    ]
  })
}

resource "aws_db_proxy" "this" {
  name                   = "${var.name}-proxy"
  engine_family          = "POSTGRESQL"
  role_arn               = aws_iam_role.proxy.arn
  vpc_subnet_ids         = var.private_subnet_ids
  vpc_security_group_ids = [var.proxy_security_group_id]
  require_tls            = true
  idle_client_timeout    = 1800

  dynamic "auth" {
    for_each = {
      admin = aws_db_instance.this.master_user_secret[0].secret_arn
      app   = aws_secretsmanager_secret.app_user.arn
    }
    content {
      description               = "${auth.key} user"
      auth_scheme               = "SECRETS"
      iam_auth                  = "REQUIRED" # clients must present an IAM token, never a password
      client_password_auth_type = "POSTGRES_SCRAM_SHA_256"
      secret_arn                = auth.value
    }
  }

  depends_on = [aws_secretsmanager_secret_version.app_user]
}

resource "aws_db_proxy_default_target_group" "this" {
  db_proxy_name = aws_db_proxy.this.name
  connection_pool_config {
    max_connections_percent      = 90
    max_idle_connections_percent = 50
    connection_borrow_timeout    = 30
  }
}

resource "aws_db_proxy_target" "this" {
  db_proxy_name          = aws_db_proxy.this.name
  target_group_name      = aws_db_proxy_default_target_group.this.name
  db_instance_identifier = aws_db_instance.this.identifier
}

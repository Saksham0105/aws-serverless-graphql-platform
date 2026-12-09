locals {
  name           = "${var.project}-${var.stage}" # bitcot-prod
  lambda_service = "${var.project}-api"          # must match `service:` in lambda/serverless.yml
}

data "aws_caller_identity" "current" {}

module "network" {
  source             = "../../modules/network"
  name               = local.name
  region             = var.region
  single_nat_gateway = var.single_nat_gateway
}

module "database" {
  source                    = "../../modules/database"
  name                      = local.name
  region                    = var.region
  private_subnet_ids        = module.network.private_subnet_ids
  db_security_group_id      = module.network.security_group_ids.db
  proxy_security_group_id   = module.network.security_group_ids.db_proxy
  replica_security_group_id = module.network.security_group_ids.db_replica
  instance_class            = var.db_instance_class
  multi_az                  = var.db_multi_az
  create_read_replica       = var.db_create_read_replica
  backup_retention_days     = var.db_backup_retention_days
  deletion_protection       = var.protect_resources
}

module "graphql_server" {
  source                    = "../../modules/ecs-service"
  name                      = local.name
  region                    = var.region
  vpc_id                    = module.network.vpc_id
  private_subnet_ids        = module.network.private_subnet_ids
  alb_security_group_id     = module.network.security_group_ids.alb
  ecs_security_group_id     = module.network.security_group_ids.ecs
  db_proxy_endpoint         = module.database.proxy_endpoint
  db_proxy_resource_id      = module.database.proxy_resource_id
  db_name                   = module.database.db_name
  db_app_user               = module.database.app_username
  internal_token_secret_arn = aws_secretsmanager_secret.internal_token.arn
  alarm_topic_arn           = aws_sns_topic.alerts.arn
  min_capacity              = var.ecs_min_capacity
  max_capacity              = var.ecs_max_capacity
  protect_resources         = var.protect_resources
}

module "auth" {
  source            = "../../modules/auth"
  name              = local.name
  callback_urls     = concat(["${module.edge.frontend_url}/"], var.extra_auth_callback_urls)
  allow_self_signup = var.allow_self_signup
  protect_resources = var.protect_resources
}

module "edge" {
  source          = "../../modules/edge"
  name            = local.name
  region          = var.region
  hosting         = var.frontend_hosting
  domain_name     = var.domain_name
  enable_waf      = var.enable_waf
  jwt_issuer      = module.auth.issuer_url
  jwt_audiences   = [module.auth.web_client_id, module.auth.ci_client_id]
  auth_domain_url = module.auth.hosted_ui_url

  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
}

module "monitoring" {
  source                  = "../../modules/monitoring"
  name                    = local.name
  region                  = var.region
  stage                   = var.stage
  lambda_service          = local.lambda_service
  alerts_topic_arn        = aws_sns_topic.alerts.arn
  alert_emails            = var.alert_emails
  http_api_id             = module.edge.http_api_id
  ecs_cluster_name        = module.graphql_server.cluster_name
  ecs_service_name        = module.graphql_server.service_name
  alb_arn_suffix          = module.graphql_server.alb_arn_suffix
  target_group_arn_suffix = module.graphql_server.target_group_arn_suffix
  db_instance_identifier  = module.database.instance_identifier
  db_replica_identifier   = module.database.replica_identifier
  db_proxy_name           = module.database.proxy_name
  monthly_budget_usd      = var.monthly_budget_usd
}

module "cicd_iam" {
  source                      = "../../modules/cicd-iam"
  name                        = local.name
  project                     = var.project
  stage                       = var.stage
  region                      = var.region
  github_repository           = var.github_repository
  github_oidc_subject_prefix  = var.github_oidc_subject_prefix
  create_oidc_provider        = var.create_github_oidc_provider
  lambda_service              = local.lambda_service
  artifacts_bucket_arn        = aws_s3_bucket.artifacts.arn
  ecr_repository_arn          = module.graphql_server.ecr_repository_arn
  ecs_cluster_name            = module.graphql_server.cluster_name
  ecs_service_name            = module.graphql_server.service_name
  ecs_execution_role_arn      = module.graphql_server.execution_role_arn
  ecs_task_role_arn           = module.graphql_server.task_role_arn
  frontend_bucket_arn         = module.edge.frontend_bucket_arn
  cloudfront_distribution_arn = module.edge.cloudfront_distribution_arn
  amplify_app_arn             = module.edge.amplify_app_arn
  amplify_branch              = coalesce(module.edge.amplify_branch, "main")
  cognito_user_pool_arn       = module.auth.user_pool_arn
  smoke_user_secret_arn       = module.auth.smoke_user_secret_arn
}

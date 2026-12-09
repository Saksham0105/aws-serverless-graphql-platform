# Lambda provisioned concurrency needs quota headroom: Lambda keeps 10 executions
# unreserved, and new accounts start at a quota of 10.
data "aws_servicequotas_service_quota" "lambda_concurrency" {
  service_code = "lambda"
  quota_code   = "L-B99A9384" # Concurrent executions
}

# Contract between Terraform (platform) and the application pipelines.
# Serverless reads these with ${ssm:/bitcot/prod/...}; GitHub Actions reads them with
# `aws ssm get-parameter`. Only identifiers and ARNs are stored here, never secret values.
locals {
  ssm_parameters = {
    artifacts_bucket       = aws_s3_bucket.artifacts.bucket
    cfn_exec_role_arn      = module.cicd_iam.cfn_exec_role_arn
    http_api_id            = module.edge.http_api_id
    http_api_authorizer_id = module.edge.http_api_authorizer_id
    cognito_user_pool_id   = module.auth.user_pool_id
    cognito_web_client_id  = module.auth.web_client_id
    cognito_ci_client_id   = module.auth.ci_client_id
    cognito_hosted_ui_url  = module.auth.hosted_ui_url
    smoke_user_secret_arn  = module.auth.smoke_user_secret_arn
    lambda_sg_id           = module.network.security_group_ids.lambda
    private_subnet_a       = module.network.private_subnet_ids[0]
    private_subnet_b       = module.network.private_subnet_ids[1]
    db_proxy_endpoint      = module.database.proxy_endpoint
    db_proxy_resource_id   = module.database.proxy_resource_id
    db_name                = module.database.db_name
    db_app_user            = module.database.app_username
    db_admin_user          = module.database.admin_username
    db_reader_user         = module.database.reader_username
    # SSM rejects empty values, and Serverless fails on missing parameters: "none" means no replica.
    db_replica_endpoint       = coalesce(module.database.replica_endpoint, "none")
    db_replica_resource_id    = coalesce(module.database.replica_resource_id, "none")
    app_user_secret_arn       = module.database.app_user_secret_arn
    graphql_server_url        = module.graphql_server.internal_url
    internal_token_secret_arn = aws_secretsmanager_secret.internal_token.arn
    origin_verify_secret_arn  = module.edge.origin_verify_secret_arn
    origin_verify_required    = tostring(module.edge.origin_verify_enforced)
    frontend_url              = module.edge.frontend_url
    frontend_hosting          = module.edge.hosting
    # Values that only exist for one hosting mode are "none" in the other.
    frontend_bucket            = coalesce(module.edge.frontend_bucket, "none")
    cloudfront_distribution_id = coalesce(module.edge.cloudfront_distribution_id, "none")
    amplify_app_id             = coalesce(module.edge.amplify_app_id, "none")
    amplify_branch             = coalesce(module.edge.amplify_branch, "none")
    ecr_repository_url         = module.graphql_server.ecr_repository_url
    ecs_cluster                = module.graphql_server.cluster_name
    ecs_service                = module.graphql_server.service_name
    ecs_task_family            = module.graphql_server.task_definition_family
    ecs_container_name         = module.graphql_server.container_name
    lambda_concurrency_profile = data.aws_servicequotas_service_quota.lambda_concurrency.value >= 100 ? "standard" : "low-quota"
  }
}

resource "aws_ssm_parameter" "this" {
  for_each = local.ssm_parameters
  name     = "/${var.project}/${var.stage}/${each.key}"
  type     = "String"
  value    = each.value
}

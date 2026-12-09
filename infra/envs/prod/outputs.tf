output "frontend_url" {
  value = module.edge.frontend_url
}

output "frontend_hosting" {
  value = module.edge.hosting
}

output "cloudfront_domain_name" {
  description = "Point your custom domain's CNAME at this (CloudFront hosting only)"
  value       = module.edge.cloudfront_domain_name
}

output "amplify_app_id" {
  value = module.edge.amplify_app_id
}

output "acm_validation_records" {
  description = "CNAME records to add at the DNS provider (Netlify) to validate the TLS certificate"
  value       = module.edge.acm_validation_records
}

output "cognito_hosted_ui_url" {
  value = module.auth.hosted_ui_url
}

output "github_actions_role_arn" {
  description = "Set as the AWS_DEPLOY_ROLE_ARN repository variable in GitHub"
  value       = module.cicd_iam.deploy_role_arn
}

output "ecr_repository_url" {
  value = module.graphql_server.ecr_repository_url
}

output "dashboard_url" {
  value = module.monitoring.dashboard_url
}

output "db_proxy_endpoint" {
  value = module.database.proxy_endpoint
}

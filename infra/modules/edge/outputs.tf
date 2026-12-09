output "frontend_url" {
  value = local.frontend_url
}

output "hosting" {
  value = var.hosting
}

# CloudFront hosting (null when hosting = amplify)
output "frontend_bucket" {
  value = one(aws_s3_bucket.frontend[*].bucket)
}

output "frontend_bucket_arn" {
  value = one(aws_s3_bucket.frontend[*].arn)
}

output "cloudfront_distribution_id" {
  value = one(aws_cloudfront_distribution.this[*].id)
}

output "cloudfront_distribution_arn" {
  value = one(aws_cloudfront_distribution.this[*].arn)
}

output "cloudfront_domain_name" {
  value = local.cloudfront_domain
}

# Amplify hosting (null when hosting = cloudfront)
output "amplify_app_id" {
  value = one(aws_amplify_app.this[*].id)
}

output "amplify_app_arn" {
  value = one(aws_amplify_app.this[*].arn)
}

output "amplify_branch" {
  value = local.use_amplify ? local.amplify_branch : null
}

# Only CloudFront can inject the secret origin header.
output "origin_verify_enforced" {
  value = local.use_cloudfront
}

output "http_api_id" {
  value = aws_apigatewayv2_api.http.id
}

output "http_api_execution_arn" {
  value = aws_apigatewayv2_api.http.execution_arn
}

output "origin_verify_secret_arn" {
  value = aws_secretsmanager_secret.origin_verify.arn
}

output "waf_web_acl_name" {
  value = try(aws_wafv2_web_acl.this[0].name, null)
}

output "acm_validation_records" {
  description = "Add these CNAME records at your DNS provider (Netlify) to validate the certificate"
  value = local.use_custom_domain ? [
    for o in aws_acm_certificate.this[0].domain_validation_options : {
      name  = o.resource_record_name
      type  = o.resource_record_type
      value = o.resource_record_value
    }
  ] : []
}

output "http_api_authorizer_id" {
  value = aws_apigatewayv2_authorizer.cognito.id
}
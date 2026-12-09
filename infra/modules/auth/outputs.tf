output "user_pool_id" {
  value = aws_cognito_user_pool.this.id
}

output "user_pool_arn" {
  value = aws_cognito_user_pool.this.arn
}

output "issuer_url" {
  description = "JWT issuer, used by the API Gateway authorizer and the WebSocket authorizer"
  value       = "https://${aws_cognito_user_pool.this.endpoint}"
}

output "hosted_ui_url" {
  value = "https://${aws_cognito_user_pool_domain.this.domain}.auth.${data.aws_region.current.region}.amazoncognito.com"
}

output "web_client_id" {
  value = aws_cognito_user_pool_client.web.id
}

output "ci_client_id" {
  value = aws_cognito_user_pool_client.ci.id
}

output "smoke_user_secret_arn" {
  value = aws_secretsmanager_secret.smoke_user.arn
}

###############################################################################
# Authentication: Amazon Cognito user pool
#
#  web client : public SPA client. OAuth2 Authorization Code + PKCE through the Cognito
#               hosted login page (sign-up, email verification and password reset built in).
#               No client secret, because a browser cannot keep one.
#  ci client  : server-side client allowed ONLY the admin password flow. The pipeline
#               uses it (with IAM permission) to sign in a dedicated smoke-test user.
#
# API Gateway validates the tokens (JWT authorizer), so unauthenticated requests never
# reach Lambda.
###############################################################################

data "aws_caller_identity" "current" {}

resource "aws_cognito_user_pool" "this" {
  name                     = "${var.name}-users"
  username_attributes      = ["email"]
  auto_verified_attributes = ["email"]
  deletion_protection      = var.protect_resources ? "ACTIVE" : "INACTIVE"
  mfa_configuration        = "OPTIONAL"

  software_token_mfa_configuration {
    enabled = true
  }

  password_policy {
    minimum_length                   = 12
    require_lowercase                = true
    require_uppercase                = true
    require_numbers                  = true
    require_symbols                  = true
    temporary_password_validity_days = 3
  }

  admin_create_user_config {
    allow_admin_create_user_only = !var.allow_self_signup
  }

  account_recovery_setting {
    recovery_mechanism {
      name     = "verified_email"
      priority = 1
    }
  }

  username_configuration {
    case_sensitive = false
  }

  verification_message_template {
    default_email_option = "CONFIRM_WITH_CODE"
    email_subject        = "Your ${var.display_name} verification code"
    email_message        = "Your verification code is {####}"
  }
}

# Hosted login page: https://<prefix>.auth.<region>.amazoncognito.com
resource "aws_cognito_user_pool_domain" "this" {
  domain       = "${var.name}-${data.aws_caller_identity.current.account_id}"
  user_pool_id = aws_cognito_user_pool.this.id
}

resource "aws_cognito_user_pool_client" "web" {
  name         = "${var.name}-web"
  user_pool_id = aws_cognito_user_pool.this.id

  generate_secret                      = false
  allowed_oauth_flows_user_pool_client = true
  allowed_oauth_flows                  = ["code"] # with PKCE; the implicit flow is deliberately not allowed
  allowed_oauth_scopes                 = ["openid", "email"]
  supported_identity_providers         = ["COGNITO"]
  callback_urls                        = var.callback_urls
  logout_urls                          = var.callback_urls

  explicit_auth_flows           = ["ALLOW_USER_SRP_AUTH", "ALLOW_REFRESH_TOKEN_AUTH"]
  prevent_user_existence_errors = "ENABLED" # sign-in does not reveal whether an email is registered
  enable_token_revocation       = true

  access_token_validity  = 60
  id_token_validity      = 60
  refresh_token_validity = 7
  token_validity_units {
    access_token  = "minutes"
    id_token      = "minutes"
    refresh_token = "days"
  }
}

resource "aws_cognito_user_pool_client" "ci" {
  name                          = "${var.name}-ci-smoke-test"
  user_pool_id                  = aws_cognito_user_pool.this.id
  generate_secret               = false
  explicit_auth_flows           = ["ALLOW_ADMIN_USER_PASSWORD_AUTH", "ALLOW_REFRESH_TOKEN_AUTH"]
  prevent_user_existence_errors = "ENABLED"
  access_token_validity         = 15
  id_token_validity             = 15
  refresh_token_validity        = 1
  token_validity_units {
    access_token  = "minutes"
    id_token      = "minutes"
    refresh_token = "days"
  }
}

# ---------------------------------------------------------------------------
# Dedicated smoke-test user. Its credentials live in Secrets Manager and are fetched
# by GitHub Actions at run time, so they are never stored in GitHub.
# ---------------------------------------------------------------------------
resource "random_password" "smoke_user" {
  length           = 32
  min_upper        = 2
  min_lower        = 2
  min_numeric      = 2
  min_special      = 2
  override_special = "!#%*-_=+"
}

resource "aws_cognito_user" "smoke" {
  user_pool_id   = aws_cognito_user_pool.this.id
  username       = var.smoke_test_email
  password       = random_password.smoke_user.result # permanent password, no forced reset
  message_action = "SUPPRESS"
  attributes = {
    email          = var.smoke_test_email
    email_verified = "true"
  }
}

resource "aws_secretsmanager_secret" "smoke_user" {
  name                    = "${var.name}/ci/smoke-test-user"
  description             = "Cognito user the deploy pipeline signs in as for end-to-end smoke tests"
  recovery_window_in_days = 0
}

resource "aws_secretsmanager_secret_version" "smoke_user" {
  secret_id     = aws_secretsmanager_secret.smoke_user.id
  secret_string = jsonencode({ username = var.smoke_test_email, password = random_password.smoke_user.result })
}

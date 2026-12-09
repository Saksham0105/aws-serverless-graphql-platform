###############################################################################
# Edge: everything public-facing sits behind ONE CDN hostname. `hosting` selects it:
#
#   cloudfront (default)                     amplify (amplify.tf)
#   https://<domain>/        -> S3 via OAC   https://main.<app>.amplifyapp.com/ -> Amplify Hosting
#   https://<domain>/graphql -> HTTP API     https://.../graphql -> HTTP API (reverse-proxy rewrite)
#
# Both give: managed TLS, CDN caching, a same-origin API (no CORS), AWS WAF in front of
# the site and the API (WAF cannot attach to an HTTP API directly) and security headers.
# CloudFront additionally adds a secret origin header, so the raw execute-api URL cannot
# bypass WAF. Amplify Hosting is the fallback for accounts where CloudFront is not yet
# enabled (new AWS accounts must be verified by AWS Support before creating distributions).
###############################################################################

terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source                = "hashicorp/aws"
      version               = ">= 6.0"
      configuration_aliases = [aws.us_east_1]
    }
    random = {
      source  = "hashicorp/random"
      version = ">= 3.6"
    }
  }
}

data "aws_caller_identity" "current" {}

locals {
  use_cloudfront    = var.hosting == "cloudfront"
  use_custom_domain = local.use_cloudfront && var.domain_name != ""
  cloudfront_domain = one(aws_cloudfront_distribution.this[*].domain_name)
  frontend_url = (local.use_cloudfront
    ? (local.use_custom_domain ? "https://${var.domain_name}" : "https://${local.cloudfront_domain}")
    : "https://${local.amplify_branch}.${one(aws_amplify_app.this[*].default_domain)}"
  )
  api_origin_id = "api-gateway"
  s3_origin_id  = "frontend-s3"

  # AWS managed CloudFront policies
  cache_optimized        = "658327ea-f89d-4fab-a63d-7e88639e58f6"
  cache_disabled         = "4135ea2d-6df8-44a3-9df3-4b5a84be39ad"
  all_viewer_except_host = "b689b0a8-53d0-40ab-baf2-68738e2966ac"

  # Same policy on either CDN. connect-src: the app itself (incl. the same-origin /graphql),
  # the WebSocket API and the Cognito domain used for the token exchange.
  content_security_policy = join("; ", [
    "default-src 'self'",
    "script-src 'self'",
    "style-src 'self'",
    "img-src 'self' data:",
    "connect-src 'self' wss://*.execute-api.${var.region}.amazonaws.com ${var.auth_domain_url}",
    "frame-ancestors 'none'",
    "base-uri 'self'",
    "object-src 'none'",
  ])
}

# ---------------------------------------------------------------------------
# HTTP API (routes and integrations are added by the Serverless stack)
# ---------------------------------------------------------------------------
resource "aws_apigatewayv2_api" "http" {
  name          = "${var.name}-http"
  protocol_type = "HTTP"
  description   = "GraphQL HTTP API. Reached through the CDN (CloudFront or Amplify Hosting)."
}

resource "aws_cloudwatch_log_group" "api_access" {
  name              = "/aws/apigateway/${var.name}-http"
  retention_in_days = 30
}

# Validates Cognito access tokens (signature, issuer, expiry, client) before Lambda runs.
# The Serverless stack attaches it to the /graphql route by id (read from SSM).
resource "aws_apigatewayv2_authorizer" "cognito" {
  api_id           = aws_apigatewayv2_api.http.id
  name             = "cognito-jwt"
  authorizer_type  = "JWT"
  identity_sources = ["$request.header.Authorization"]
  jwt_configuration {
    issuer   = var.jwt_issuer
    audience = var.jwt_audiences # for Cognito access tokens this is checked against client_id
  }
}

resource "aws_apigatewayv2_stage" "default" {
  api_id      = aws_apigatewayv2_api.http.id
  name        = "$default"
  auto_deploy = true

  # Throttling: protects Lambda, RDS Proxy and the account concurrency pool from floods.
  default_route_settings {
    throttling_burst_limit   = var.api_burst_limit
    throttling_rate_limit    = var.api_rate_limit
    detailed_metrics_enabled = true
  }

  access_log_settings {
    destination_arn = aws_cloudwatch_log_group.api_access.arn
    format = jsonencode({
      requestId        = "$context.requestId"
      ip               = "$context.identity.sourceIp"
      method           = "$context.httpMethod"
      path             = "$context.path"
      status           = "$context.status"
      latencyMs        = "$context.responseLatency"
      integrationError = "$context.integrationErrorMessage"
      userAgent        = "$context.identity.userAgent"
    })
  }
}

# ---------------------------------------------------------------------------
# Origin-verify secret (CloudFront -> API). It is checked in the GraphQL Lambda.
# ---------------------------------------------------------------------------
resource "random_password" "origin_verify" {
  length  = 48
  special = false
}

resource "aws_secretsmanager_secret" "origin_verify" {
  name                    = "${var.name}/edge/origin-verify"
  description             = "Shared header value CloudFront adds to API requests"
  recovery_window_in_days = 0
}

resource "aws_secretsmanager_secret_version" "origin_verify" {
  secret_id     = aws_secretsmanager_secret.origin_verify.id
  secret_string = random_password.origin_verify.result
}

# ---------------------------------------------------------------------------
# Frontend bucket (CloudFront hosting only): private, encrypted, versioned and TLS-only
# ---------------------------------------------------------------------------
resource "aws_s3_bucket" "frontend" {
  count         = local.use_cloudfront ? 1 : 0
  bucket        = "${var.name}-frontend-${data.aws_caller_identity.current.account_id}"
  force_destroy = true # contents are build artifacts that can be reproduced from git
}

resource "aws_s3_bucket_public_access_block" "frontend" {
  count                   = local.use_cloudfront ? 1 : 0
  bucket                  = aws_s3_bucket.frontend[0].id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "frontend" {
  count  = local.use_cloudfront ? 1 : 0
  bucket = aws_s3_bucket.frontend[0].id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "frontend" {
  count  = local.use_cloudfront ? 1 : 0
  bucket = aws_s3_bucket.frontend[0].id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_versioning" "frontend" {
  count  = local.use_cloudfront ? 1 : 0
  bucket = aws_s3_bucket.frontend[0].id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "frontend" {
  count  = local.use_cloudfront ? 1 : 0
  bucket = aws_s3_bucket.frontend[0].id
  rule {
    id     = "expire-old-versions"
    status = "Enabled"
    filter {}
    noncurrent_version_expiration {
      noncurrent_days = 30
    }
  }
}

resource "aws_s3_bucket_policy" "frontend" {
  count  = local.use_cloudfront ? 1 : 0
  bucket = aws_s3_bucket.frontend[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "AllowCloudFrontOACOnly"
        Effect    = "Allow"
        Principal = { Service = "cloudfront.amazonaws.com" }
        Action    = "s3:GetObject"
        Resource  = "${aws_s3_bucket.frontend[0].arn}/*"
        Condition = { StringEquals = { "AWS:SourceArn" = aws_cloudfront_distribution.this[0].arn } }
      },
      {
        Sid       = "DenyInsecureTransport"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:*"
        Resource  = [aws_s3_bucket.frontend[0].arn, "${aws_s3_bucket.frontend[0].arn}/*"]
        Condition = { Bool = { "aws:SecureTransport" = "false" } }
      },
    ]
  })
  depends_on = [aws_s3_bucket_public_access_block.frontend]
}

# ---------------------------------------------------------------------------
# TLS certificate (CloudFront requires us-east-1)
# ---------------------------------------------------------------------------
resource "aws_acm_certificate" "this" {
  count             = local.use_custom_domain ? 1 : 0
  provider          = aws.us_east_1
  domain_name       = var.domain_name
  validation_method = "DNS"
  lifecycle {
    create_before_destroy = true
  }
}

# Waits until the validation CNAME (see the acm_validation_records output) exists in external DNS (Netlify).
resource "aws_acm_certificate_validation" "this" {
  count           = local.use_custom_domain ? 1 : 0
  provider        = aws.us_east_1
  certificate_arn = aws_acm_certificate.this[0].arn
  timeouts {
    create = "60m"
  }
}

# ---------------------------------------------------------------------------
# CloudFront
# ---------------------------------------------------------------------------
resource "aws_cloudfront_origin_access_control" "frontend" {
  count                             = local.use_cloudfront ? 1 : 0
  name                              = "${var.name}-frontend"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

# SPA routing at the edge: /tasks/42 -> /index.html. A function is used instead of
# custom error responses, which would also rewrite real API 403/404 errors.
resource "aws_cloudfront_function" "spa_rewrite" {
  count   = local.use_cloudfront ? 1 : 0
  name    = "${var.name}-spa-rewrite"
  runtime = "cloudfront-js-2.0"
  publish = true
  code    = <<-JS
    function handler(event) {
      var req = event.request;
      if (!req.uri.includes('.')) { req.uri = '/index.html'; }
      return req;
    }
  JS
}

resource "aws_cloudfront_response_headers_policy" "security" {
  count = local.use_cloudfront ? 1 : 0
  name  = "${var.name}-security-headers"
  security_headers_config {
    strict_transport_security {
      access_control_max_age_sec = 31536000
      include_subdomains         = true
      preload                    = true
      override                   = true
    }
    content_type_options {
      override = true
    }
    frame_options {
      frame_option = "DENY"
      override     = true
    }
    referrer_policy {
      referrer_policy = "strict-origin-when-cross-origin"
      override        = true
    }
    content_security_policy {
      content_security_policy = local.content_security_policy
      override                = true
    }
  }
}

resource "aws_cloudfront_distribution" "this" {
  count               = local.use_cloudfront ? 1 : 0
  enabled             = true
  comment             = "${var.name} frontend + GraphQL API"
  default_root_object = "index.html"
  price_class         = "PriceClass_200" # includes India; excludes the most expensive edges
  http_version        = "http2and3"
  is_ipv6_enabled     = true
  aliases             = local.use_custom_domain ? [var.domain_name] : []
  web_acl_id          = var.enable_waf ? aws_wafv2_web_acl.this[0].arn : null

  origin {
    origin_id                = local.s3_origin_id
    domain_name              = aws_s3_bucket.frontend[0].bucket_regional_domain_name
    origin_access_control_id = aws_cloudfront_origin_access_control.frontend[0].id
  }

  origin {
    origin_id   = local.api_origin_id
    domain_name = replace(aws_apigatewayv2_api.http.api_endpoint, "https://", "")
    custom_header {
      name  = "x-origin-verify"
      value = random_password.origin_verify.result
    }
    custom_origin_config {
      http_port              = 80
      https_port             = 443
      origin_protocol_policy = "https-only"
      origin_ssl_protocols   = ["TLSv1.2"]
    }
  }

  # Static assets: long cache. Vite emits content-hashed file names, and CI sets
  # `Cache-Control: immutable` on assets and `no-cache` on index.html.
  default_cache_behavior {
    target_origin_id           = local.s3_origin_id
    viewer_protocol_policy     = "redirect-to-https"
    allowed_methods            = ["GET", "HEAD", "OPTIONS"]
    cached_methods             = ["GET", "HEAD"]
    compress                   = true
    cache_policy_id            = local.cache_optimized
    response_headers_policy_id = aws_cloudfront_response_headers_policy.security[0].id
    function_association {
      event_type   = "viewer-request"
      function_arn = aws_cloudfront_function.spa_rewrite[0].arn
    }
  }

  # GraphQL API: never cached; all viewer headers are forwarded except Host.
  ordered_cache_behavior {
    path_pattern             = "/graphql"
    target_origin_id         = local.api_origin_id
    viewer_protocol_policy   = "https-only"
    allowed_methods          = ["GET", "HEAD", "OPTIONS", "PUT", "POST", "PATCH", "DELETE"]
    cached_methods           = ["GET", "HEAD"]
    compress                 = true
    cache_policy_id          = local.cache_disabled
    origin_request_policy_id = local.all_viewer_except_host
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    cloudfront_default_certificate = !local.use_custom_domain
    acm_certificate_arn            = local.use_custom_domain ? aws_acm_certificate_validation.this[0].certificate_arn : null
    ssl_support_method             = local.use_custom_domain ? "sni-only" : null
    minimum_protocol_version       = local.use_custom_domain ? "TLSv1.2_2021" : "TLSv1"
  }
}

# ---------------------------------------------------------------------------
# AWS WAF (CloudFront scope, so it lives in us-east-1). Attached to the distribution,
# or associated with the Amplify app (amplify.tf).
# ---------------------------------------------------------------------------
resource "aws_wafv2_web_acl" "this" {
  count    = var.enable_waf ? 1 : 0
  provider = aws.us_east_1
  name     = "${var.name}-edge"
  scope    = "CLOUDFRONT"

  default_action {
    allow {}
  }

  rule {
    name     = "rate-limit-per-ip"
    priority = 0
    action {
      block {}
    }
    statement {
      rate_based_statement {
        limit              = var.waf_rate_limit_per_5min
        aggregate_key_type = "IP"
      }
    }
    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "rate-limit-per-ip"
      sampled_requests_enabled   = true
    }
  }

  dynamic "rule" {
    for_each = {
      AWSManagedRulesAmazonIpReputationList = 1
      AWSManagedRulesCommonRuleSet          = 2
      AWSManagedRulesKnownBadInputsRuleSet  = 3
    }
    content {
      name     = rule.key
      priority = rule.value
      override_action {
        none {}
      }
      statement {
        managed_rule_group_statement {
          vendor_name = "AWS"
          name        = rule.key
        }
      }
      visibility_config {
        cloudwatch_metrics_enabled = true
        metric_name                = rule.key
        sampled_requests_enabled   = true
      }
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "${var.name}-edge"
    sampled_requests_enabled   = true
  }
}

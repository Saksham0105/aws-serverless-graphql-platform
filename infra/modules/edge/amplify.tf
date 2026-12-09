###############################################################################
# Amplify Hosting (hosting = "amplify"). It is used when CloudFront cannot be enabled
# on the account. Amplify serves the SPA from its own managed CloudFront distribution:
#
#   /graphql  -> reverse-proxy rewrite (status 200) to the HTTP API: same origin, no CORS
#   /<route>  -> /index.html (SPA routing; files with an extension are served as-is)
#
# There is no Git connection. CI uploads the built `dist/` as a manual deployment, so
# the same pipeline (tests -> backend -> frontend -> smoke test) stays in control.
#
# Difference from CloudFront: Amplify cannot add a secret header to proxied requests,
# so the Lambda origin-verify check is turned off (SSM origin_verify_required = false).
# The API still requires a valid Cognito JWT on every request, and is throttled.
###############################################################################

locals {
  use_amplify    = !local.use_cloudfront
  amplify_branch = "main"

  # Security and cache headers (Amplify's equivalent of the CloudFront response headers policy).
  # Sent as the JSON list Amplify stores and returns, so plans stay clean (no diff each run).
  amplify_custom_headers = jsonencode([
    {
      pattern = "**"
      headers = [
        { key = "Strict-Transport-Security", value = "max-age=31536000; includeSubDomains; preload" },
        { key = "X-Content-Type-Options", value = "nosniff" },
        { key = "X-Frame-Options", value = "DENY" },
        { key = "Referrer-Policy", value = "strict-origin-when-cross-origin" },
        { key = "Content-Security-Policy", value = local.content_security_policy },
      ]
    },
    {
      # Vite emits content-hashed file names under /assets.
      pattern = "/assets/**"
      headers = [{ key = "Cache-Control", value = "public, max-age=31536000, immutable" }]
    },
    {
      pattern = "/index.html"
      headers = [{ key = "Cache-Control", value = "no-cache, no-store, must-revalidate" }]
    },
  ])
}

resource "aws_amplify_app" "this" {
  count    = local.use_amplify ? 1 : 0
  name     = "${var.name}-frontend"
  platform = "WEB"

  custom_headers = local.amplify_custom_headers

  # Rules are evaluated in order: the API proxy must come before the SPA fallback.
  custom_rule {
    source = "/graphql"
    target = "${aws_apigatewayv2_api.http.api_endpoint}/graphql"
    status = "200"
  }

  custom_rule {
    source = "</^[^.]+$|\\.(?!(css|gif|ico|jpg|js|png|txt|svg|woff|woff2|ttf|map|json|webp)$)([^.]+$)/>"
    target = "/index.html"
    status = "200"
  }
}

resource "aws_amplify_branch" "main" {
  count             = local.use_amplify ? 1 : 0
  app_id            = aws_amplify_app.this[0].id
  branch_name       = local.amplify_branch
  stage             = "PRODUCTION"
  framework         = "React"
  enable_auto_build = false # deployments come from CI (manual deployment API)
}

# Same CLOUDFRONT-scope web ACL as the CloudFront path; Amplify fronts the app with
# CloudFront, so the ACL also filters /graphql before it is proxied to the API.
resource "aws_wafv2_web_acl_association" "amplify" {
  count        = local.use_amplify && var.enable_waf ? 1 : 0
  provider     = aws.us_east_1
  resource_arn = aws_amplify_app.this[0].arn
  web_acl_arn  = aws_wafv2_web_acl.this[0].arn
}

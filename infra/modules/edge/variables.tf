variable "name" {
  type = string
}

variable "region" {
  type = string
}

variable "hosting" {
  description = "Frontend CDN: cloudfront (S3 + CloudFront) or amplify (Amplify Hosting)"
  type        = string
  default     = "cloudfront"
  validation {
    condition     = contains(["cloudfront", "amplify"], var.hosting)
    error_message = "hosting must be cloudfront or amplify."
  }
}

variable "domain_name" {
  description = "Custom domain (e.g. app.example.com), CloudFront hosting only. Empty = use the *.cloudfront.net domain."
  type        = string
  default     = ""
}

variable "enable_waf" {
  type    = bool
  default = true
}

variable "waf_rate_limit_per_5min" {
  description = "Requests allowed per client IP per 5 minutes before WAF blocks"
  type        = number
  default     = 1000
}

variable "api_rate_limit" {
  description = "Steady-state requests per second allowed by API Gateway"
  type        = number
  default     = 100
}

variable "api_burst_limit" {
  type    = number
  default = 200
}

variable "jwt_issuer" {
  description = "Cognito user pool issuer URL"
  type        = string
}

variable "jwt_audiences" {
  description = "App client ids whose tokens the API accepts"
  type        = list(string)
}

variable "auth_domain_url" {
  description = "Cognito hosted UI origin (allowed in CSP connect-src for the token exchange)"
  type        = string
}
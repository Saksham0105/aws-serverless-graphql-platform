variable "name" {
  type = string
}

variable "display_name" {
  description = "Product name shown in verification emails"
  type        = string
  default     = "Bitcot Task Board"
}

variable "callback_urls" {
  description = "Allowed OAuth redirect and logout URLs (the frontend origin with a trailing slash)"
  type        = list(string)
}

variable "allow_self_signup" {
  description = "Let anyone create an account from the hosted login page (email verification required)"
  type        = bool
  default     = true
}

variable "smoke_test_email" {
  description = "Username of the CI smoke-test user (does not need to be a real mailbox)"
  type        = string
  default     = "smoke-test@example.com"
}

variable "protect_resources" {
  type    = bool
  default = true
}

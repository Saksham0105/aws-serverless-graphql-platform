terraform {
  required_version = ">= 1.10" # needed for S3-native state locking (use_lockfile)

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }

  # Partial configuration: the bucket name contains the account id, so it is passed at init:
  #   terraform init -backend-config=backend.hcl
  backend "s3" {
    key          = "bitcot/prod/terraform.tfstate"
    encrypt      = true
    use_lockfile = true # S3 conditional-write lock, so no DynamoDB lock table is needed any more
  }
}

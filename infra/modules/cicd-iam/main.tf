###############################################################################
# CI/CD identity
#
#  GitHub Actions --OIDC--> gha-deploy role   (no long-lived AWS keys anywhere)
#       |  trust is limited to this repo's `main` branch and `production` environment
#       |
#       +-- can push images, update ECS, publish the frontend (S3/CloudFront or Amplify), invoke migrate, read SSM
#       +-- can deploy CloudFormation stacks named bitcot-api-* ONLY by passing:
#
#  cfn-exec role (assumed by CloudFormation itself), which may create Lambda,
#  API Gateway, DynamoDB and IAM roles, but only with the bitcot-api-* prefix.
#
#  So a compromised workflow cannot create arbitrary IAM roles: it can only ask
#  CloudFormation to deploy resources inside a fenced naming scope.
###############################################################################

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

locals {
  account = data.aws_caller_identity.current.account_id
  region  = var.region
  svc     = var.lambda_service # e.g. bitcot-api
}

resource "aws_iam_openid_connect_provider" "github" {
  count          = var.create_oidc_provider ? 1 : 0
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

data "aws_iam_openid_connect_provider" "github" {
  count = var.create_oidc_provider ? 0 : 1
  url   = "https://token.actions.githubusercontent.com"
}

locals {
  # GitHub's immutable subject format includes owner and repo ids
  # (repo:<owner>@<id>/<repo>@<id>), so a re-created repo with the same name cannot assume the role.
  oidc_subject_prefix = coalesce(var.github_oidc_subject_prefix, "repo:${var.github_repository}")
  oidc_provider_arn   = var.create_oidc_provider ? aws_iam_openid_connect_provider.github[0].arn : data.aws_iam_openid_connect_provider.github[0].arn
}

# ------------------------------ Deploy role ---------------------------------
resource "aws_iam_role" "deploy" {
  name                 = "${var.name}-gha-deploy"
  max_session_duration = 3600
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = local.oidc_provider_arn }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = { "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com" }
        StringLike = {
          "token.actions.githubusercontent.com:sub" = [
            "${local.oidc_subject_prefix}:ref:refs/heads/main",
            "${local.oidc_subject_prefix}:environment:production",
          ]
        }
      }
    }]
  })
}

# Frontend publishing: S3 sync + invalidation (CloudFront hosting) or a manual
# deployment to the Amplify branch (Amplify hosting).
locals {
  # Placeholders keep the unused branch renderable for linters (only one branch is applied).
  amplify_app_arn             = coalesce(var.amplify_app_arn, "unused")
  frontend_bucket_arn         = coalesce(var.frontend_bucket_arn, "unused")
  cloudfront_distribution_arn = coalesce(var.cloudfront_distribution_arn, "unused")

  # Encoded per branch: the two statement lists have different shapes.
  frontend_statements = jsondecode(var.amplify_app_arn != null ? jsonencode([
    {
      Sid    = "AmplifyManualDeploy"
      Effect = "Allow"
      Action = ["amplify:CreateDeployment", "amplify:StartDeployment", "amplify:GetJob", "amplify:ListJobs", "amplify:StopJob", "amplify:GetBranch"]
      Resource = [
        "${local.amplify_app_arn}/branches/${var.amplify_branch}",
        "${local.amplify_app_arn}/branches/${var.amplify_branch}/jobs/*",
        "${local.amplify_app_arn}/branches/${var.amplify_branch}/deployments/*",
      ]
    },
    ]) : jsonencode([
    {
      Sid      = "FrontendBucket"
      Effect   = "Allow"
      Action   = ["s3:ListBucket", "s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
      Resource = [local.frontend_bucket_arn, "${local.frontend_bucket_arn}/*"]
    },
    {
      Sid      = "CloudFrontInvalidate"
      Effect   = "Allow"
      Action   = ["cloudfront:CreateInvalidation", "cloudfront:GetInvalidation"]
      Resource = local.cloudfront_distribution_arn
    },
  ]))
}

resource "aws_iam_role_policy" "deploy" {
  name = "deploy"
  role = aws_iam_role.deploy.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat([
      {
        Sid    = "ReadDeployConfig"
        Effect = "Allow"
        Action = ["ssm:GetParameter", "ssm:GetParameters", "ssm:GetParametersByPath"]
        Resource = [
          "arn:${data.aws_partition.current.partition}:ssm:${local.region}:${local.account}:parameter/${var.project}/${var.stage}",
          "arn:${data.aws_partition.current.partition}:ssm:${local.region}:${local.account}:parameter/${var.project}/${var.stage}/*",
        ]
      },
      {
        Sid      = "ServerlessInfoReadOnly"
        Effect   = "Allow"
        Action   = ["apigateway:GET"]
        Resource = "arn:${data.aws_partition.current.partition}:apigateway:${local.region}::/*"
      },
      # ---- Serverless Framework ----
      {
        Sid      = "ServerlessStack"
        Effect   = "Allow"
        Action   = ["cloudformation:*"]
        Resource = "arn:${data.aws_partition.current.partition}:cloudformation:${local.region}:${local.account}:stack/${local.svc}-${var.stage}/*"
      },
      {
        Sid      = "CloudFormationReadOnly"
        Effect   = "Allow"
        Action   = ["cloudformation:ValidateTemplate", "cloudformation:DescribeStacks", "cloudformation:ListStacks"]
        Resource = "*"
      },
      {
        Sid       = "PassOnlyTheCfnExecRole"
        Effect    = "Allow"
        Action    = "iam:PassRole"
        Resource  = aws_iam_role.cfn_exec.arn
        Condition = { StringEquals = { "iam:PassedToService" = "cloudformation.amazonaws.com" } }
      },
      {
        Sid      = "Artifacts"
        Effect   = "Allow"
        Action   = ["s3:ListBucket", "s3:GetObject", "s3:PutObject", "s3:DeleteObject", "s3:GetBucketLocation", "s3:GetEncryptionConfiguration", "s3:PutBucketPolicy", "s3:GetBucketPolicy"]
        Resource = [var.artifacts_bucket_arn, "${var.artifacts_bucket_arn}/*"]
      },
      {
        Sid      = "LambdaReadAndMigrate"
        Effect   = "Allow"
        Action   = ["lambda:GetFunction", "lambda:ListVersionsByFunction", "lambda:InvokeFunction", "lambda:GetFunctionConfiguration"]
        Resource = "arn:${data.aws_partition.current.partition}:lambda:${local.region}:${local.account}:function:${local.svc}-${var.stage}-*"
      },
      # ---- ECS / ECR ----
      {
        Sid      = "EcrAuth"
        Effect   = "Allow"
        Action   = "ecr:GetAuthorizationToken"
        Resource = "*"
      },
      {
        Sid    = "EcrPush"
        Effect = "Allow"
        Action = [
          "ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:CompleteLayerUpload", "ecr:DescribeImages",
          "ecr:DescribeImageScanFindings", "ecr:InitiateLayerUpload", "ecr:PutImage", "ecr:UploadLayerPart",
        ]
        Resource = var.ecr_repository_arn
      },
      {
        Sid      = "EcsTaskDefinitions" # these actions do not support resource-level permissions
        Effect   = "Allow"
        Action   = ["ecs:RegisterTaskDefinition", "ecs:DescribeTaskDefinition"]
        Resource = "*"
      },
      {
        Sid      = "EcsDeployService"
        Effect   = "Allow"
        Action   = ["ecs:UpdateService", "ecs:DescribeServices"]
        Resource = "arn:${data.aws_partition.current.partition}:ecs:${local.region}:${local.account}:service/${var.ecs_cluster_name}/${var.ecs_service_name}"
      },
      {
        Sid       = "PassEcsTaskRoles"
        Effect    = "Allow"
        Action    = "iam:PassRole"
        Resource  = [var.ecs_execution_role_arn, var.ecs_task_role_arn]
        Condition = { StringEquals = { "iam:PassedToService" = "ecs-tasks.amazonaws.com" } }
      },
      ], local.frontend_statements, [
      # ---- Smoke test: sign in as the dedicated test user ----
      {
        Sid      = "ReadSmokeTestCredentials"
        Effect   = "Allow"
        Action   = "secretsmanager:GetSecretValue"
        Resource = var.smoke_user_secret_arn
      },
      {
        Sid      = "SignInSmokeTestUser"
        Effect   = "Allow"
        Action   = "cognito-idp:AdminInitiateAuth"
        Resource = var.cognito_user_pool_arn
      },
      # ---- Post-deploy verification (alarm bake window) ----
      {
        Sid      = "ReadAlarms"
        Effect   = "Allow"
        Action   = ["cloudwatch:DescribeAlarms"]
        Resource = "*"
      },
    ])
  })
}

# --------------------------- CloudFormation exec role -----------------------
resource "aws_iam_role" "cfn_exec" {
  name = "${var.name}-cfn-exec"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "cloudformation.amazonaws.com" }
      Action    = "sts:AssumeRole"
      Condition = { StringEquals = { "aws:SourceAccount" = local.account } }
    }]
  })
}

resource "aws_iam_role_policy" "cfn_exec" {
  name = "serverless-stack"
  role = aws_iam_role.cfn_exec.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "Lambda"
        Effect   = "Allow"
        Action   = "lambda:*"
        Resource = "arn:${data.aws_partition.current.partition}:lambda:${local.region}:${local.account}:function:${local.svc}-${var.stage}-*"
      },
      {
        Sid      = "ApiGateway"
        Effect   = "Allow"
        Action   = ["apigateway:GET", "apigateway:POST", "apigateway:PUT", "apigateway:PATCH", "apigateway:DELETE", "apigateway:TagResource", "apigateway:UntagResource"]
        Resource = "arn:${data.aws_partition.current.partition}:apigateway:${local.region}::/*"
      },
      {
        Sid      = "DynamoDb"
        Effect   = "Allow"
        Action   = "dynamodb:*"
        Resource = "arn:${data.aws_partition.current.partition}:dynamodb:${local.region}:${local.account}:table/${local.svc}-${var.stage}-*"
      },
      {
        Sid    = "FunctionRolesInFencedNamespace"
        Effect = "Allow"
        Action = [
          "iam:CreateRole", "iam:DeleteRole", "iam:GetRole", "iam:UpdateRole", "iam:TagRole", "iam:UntagRole",
          "iam:PutRolePolicy", "iam:DeleteRolePolicy", "iam:GetRolePolicy",
          "iam:AttachRolePolicy", "iam:DetachRolePolicy", "iam:PassRole", "iam:UpdateAssumeRolePolicy",
        ]
        Resource = "arn:${data.aws_partition.current.partition}:iam::${local.account}:role/${local.svc}-${var.stage}-*"
      },
      {
        Sid    = "LogGroups"
        Effect = "Allow"
        Action = "logs:*"
        Resource = [
          "arn:${data.aws_partition.current.partition}:logs:${local.region}:${local.account}:log-group:/aws/lambda/${local.svc}-${var.stage}-*",
        ]
      },
      {
        Sid      = "LogsDescribe"
        Effect   = "Allow"
        Action   = ["logs:DescribeLogGroups", "logs:CreateLogDelivery", "logs:GetLogDelivery", "logs:UpdateLogDelivery", "logs:DeleteLogDelivery", "logs:ListLogDeliveries"]
        Resource = "*"
      },
      {
        Sid      = "LambdaProvisionedConcurrencyAutoscaling"
        Effect   = "Allow"
        Action   = ["application-autoscaling:*"]
        Resource = "*"
      },
      {
        Sid       = "AutoscalingServiceLinkedRole"
        Effect    = "Allow"
        Action    = "iam:CreateServiceLinkedRole"
        Resource  = "*"
        Condition = { StringEquals = { "iam:AWSServiceName" = "lambda.application-autoscaling.amazonaws.com" } }
      },
      {
        Sid      = "ReadArtifacts"
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:GetObjectVersion"]
        Resource = "${var.artifacts_bucket_arn}/*"
      },
      {
        Sid      = "VpcLambdaPrereqs"
        Effect   = "Allow"
        Action   = ["ec2:DescribeSecurityGroups", "ec2:DescribeSubnets", "ec2:DescribeVpcs", "ec2:DescribeNetworkInterfaces"]
        Resource = "*"
      },
    ]
  })
}

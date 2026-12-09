output "deploy_role_arn" {
  value = aws_iam_role.deploy.arn
}

output "cfn_exec_role_arn" {
  value = aws_iam_role.cfn_exec.arn
}

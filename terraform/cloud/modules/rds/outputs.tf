output "endpoint" {
  description = "RDS connection endpoint"
  value       = aws_db_instance.main.endpoint
}

output "security_group_id" {
  description = "RDS security group ID (DMS 연동용)"
  value       = aws_security_group.rds.id
}

output "master_user_secret_arn" {
  description = "RDS 마스터 패스워드 Secrets Manager ARN (DMS 타겟 엔드포인트 자동 인증용)"
  value       = aws_db_instance.main.master_user_secret[0].secret_arn
}

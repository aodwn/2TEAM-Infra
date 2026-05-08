output "replication_instance_arn" {
  description = "DMS 복제 인스턴스 ARN"
  value       = aws_dms_replication_instance.main.replication_instance_arn
}

output "replication_task_arn" {
  description = "DMS 복제 태스크 ARN"
  value       = aws_dms_replication_task.main.replication_task_arn
}

output "security_group_id" {
  description = "DMS 복제 인스턴스 SG ID"
  value       = aws_security_group.dms.id
}

output "eks_cluster_name" {
  value = module.eks.cluster_name
}

output "eks_cluster_endpoint" {
  value = module.eks.cluster_endpoint
}

output "rds_endpoint" {
  value = module.rds.endpoint
}

output "alb_dns_name" {
  value = module.alb.alb_dns_name
}

output "cloudfront_domain" {
  value = module.cloudfront.domain_name
}

output "dms_task_arn" {
  description = "DMS 복제 태스크 ARN (all.yml dms_task_arn 참조용)"
  value       = module.dms.replication_task_arn
}

output "rds_host" {
  description = "RDS 엔드포인트 호스트 (포트 제외, all.yml rds_endpoint 참조용)"
  value       = local.rds_host
}

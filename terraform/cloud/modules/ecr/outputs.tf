output "frontend_repository_url" {
  description = "URL of the frontend ECR repository"
  value       = aws_ecr_repository.frontend.repository_url
}

output "backend_repository_url" {
  description = "URL of the backend ECR repository"
  value       = aws_ecr_repository.backend.repository_url
}

# Harbor replication 전용 Access Key
# sensitive = true: terraform output 시 평문 노출 방지
# Harbor endpoint 등록 시 수동으로 terraform output -raw 사용
output "harbor_replication_access_key_id" {
  description = "Access Key ID for Harbor ECR replication (use: terraform output -raw harbor_replication_access_key_id)"
  value       = aws_iam_access_key.harbor_replication.id
  sensitive   = true
}

output "harbor_replication_secret_access_key" {
  description = "Secret Access Key for Harbor ECR replication (use: terraform output -raw harbor_replication_secret_access_key)"
  value       = aws_iam_access_key.harbor_replication.secret
  sensitive   = true
}

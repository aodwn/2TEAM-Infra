output "backup_bucket_name" {
  description = "Name of the DB backup S3 bucket"
  value       = aws_s3_bucket.backup.id
}

output "logs_bucket_name" {
  description = "Name of the ALB/CF/WAF logs S3 bucket"
  value       = aws_s3_bucket.logs.id
}

output "static_bucket_name" {
  description = "Name of the static assets S3 bucket"
  value       = aws_s3_bucket.static.id
}

output "static_bucket_regional_domain_name" {
  description = "Regional domain name of the static assets S3 bucket"
  value       = aws_s3_bucket.static.bucket_regional_domain_name
}

output "logs_bucket_arn" {
  description = "ARN of the logs S3 bucket (for VPC Flow Logs, WAF logging)"
  value       = aws_s3_bucket.logs.arn
}

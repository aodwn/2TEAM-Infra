output "domain_name" {
  description = "CloudFront distribution domain name"
  value       = aws_cloudfront_distribution.main.domain_name
}

output "distribution_id" {
  description = "CloudFront Distribution ID (burst.sh origin 전환 API 호출용)"
  value       = aws_cloudfront_distribution.main.id
}

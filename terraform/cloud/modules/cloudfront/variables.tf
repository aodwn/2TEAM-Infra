variable "project_name" { type = string }
variable "waf_web_acl_arn" { type = string }
variable "static_bucket_regional_domain_name" { type = string }
variable "alb_dns_name" { type = string }

variable "nginx_nlb_dns_name" {
  description = "nginx ingress Internal NLB DNS (CloudFront origin domain_name — Host 헤더로 사용)"
  type        = string
}

variable "acm_certificate_arn" {
  description = "core-flow.site ACM 인증서 ARN (us-east-1, CloudFront 대체 도메인용)"
  type        = string
  default     = ""
}

variable "domain_aliases" {
  description = "CloudFront 대체 도메인 목록 (e.g. [\"core-flow.site\"])"
  type        = list(string)
  default     = []
}

variable "nginx_nlb_arn" {
  description = "nginx ingress Internal NLB ARN (CloudFront VPC Origin - nginx - EKS pod)"
  type        = string
}

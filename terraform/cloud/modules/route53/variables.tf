variable "vpc_id" { type = string }
variable "alb_dns_name" { type = string }
variable "alb_zone_id" { type = string }
variable "onprem_target_ip" { type = string }

# 온프레미스 도쿄 VPC ID — Private Zone을 도쿄 VPC에도 연결하여 automation EC2에서 DNS 조회 가능
variable "onprem_vpc_id" {
  type    = string
  default = ""
}

# public zone — core-flow.site 가중치 레코드용
variable "public_hosted_zone_id" {
  description = "core-flow.site 퍼블릭 호스팅 존 ID"
  type        = string
  default     = "Z09821662227RFW2W1C9L"
}

variable "public_domain" {
  description = "퍼블릭 도메인 이름"
  type        = string
  default     = "core-flow.site"
}

variable "cloudfront_domain_name" {
  description = "CloudFront 배포 도메인 (cloud 가중치 레코드 alias 대상)"
  type        = string
}

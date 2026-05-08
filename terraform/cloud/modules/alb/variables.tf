variable "project_name" {
  description = "Base project name"
  type        = string
}

variable "vpc_id" {
  description = "VPC ID where the ALB will be deployed"
  type        = string
}

variable "subnets" {
  description = "List of private subnets for the internal ALB"
  type        = list(string)
}

variable "logs_bucket_id" {
  description = "ID of the S3 bucket to store ALB access logs"
  type        = string
}

variable "vpc_cidr" {
  description = "VPC CIDR block — ALB SG ingress 허용 범위 (VPC Origin 트래픽)"
  type        = string
}

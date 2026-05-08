variable "vpc_cidr" {
  description = "CIDR block for VPC"
  type        = string
}

variable "cluster_name" {
  description = "EKS Cluster name for tagging subnets"
  type        = string
}

variable "logs_bucket_arn" {
  description = "ARN of the logs S3 bucket for VPC Flow Logs"
  type        = string
}

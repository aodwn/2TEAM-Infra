variable "cluster_name" {
  description = "EKS Cluster name"
  type        = string
}

variable "vpc_id" {
  description = "VPC ID"
  type        = string
}

variable "subnets" {
  description = "Private subnets for EKS cluster nodes and control plane"
  type        = list(string)
}

variable "onprem_cidr" {
  description = "On-premise primary CIDR for API server access"
  type        = string
}

variable "onprem_cidr_secondary" {
  description = "On-premise secondary CIDR"
  type        = string
  default     = ""
}

variable "automation_role_name" {
  description = "온프레미스 automation EC2 IAM Role 이름 (access_entries 등록용). onpre remote state에서 자동 조회."
  type        = string
}

variable "vpc_cidr" {
  description = "VPC CIDR (nginx NLB SG inbound 허용 대역)"
  type        = string
}

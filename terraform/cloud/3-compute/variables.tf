variable "aws_region" {
  type    = string
  default = "ap-northeast-2"
}

variable "project_name" {
  type    = string
  default = "hometax"
}

variable "vpc_cidr" {
  type    = string
  default = "172.20.0.0/16"
}

variable "onprem_cidr" {
  type = string
}

variable "onprem_cidr_secondary" {
  type    = string
  default = ""
}

variable "onprem_db_password" {
  description = "온프레미스 PostgreSQL hometax 유저 패스워드 (SSM SecureString으로 저장됨)"
  type        = string
  sensitive   = true
  default     = "hometax"
}


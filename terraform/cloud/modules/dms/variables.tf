variable "vpc_id" {
  description = "VPC ID where DMS replication instance is deployed"
  type        = string
}

variable "subnets" {
  description = "Private subnet IDs for DMS replication subnet group"
  type        = list(string)
}

variable "onprem_cidr" {
  description = "On-premise primary CIDR (VPC Peering 대역)"
  type        = string
}

variable "onprem_cidr_secondary" {
  description = "On-premise secondary CIDR"
  type        = string
  default     = ""
}

variable "rds_security_group_id" {
  description = "RDS security group ID (DMS → RDS ingress 룰 추가용)"
  type        = string
}

variable "rds_endpoint" {
  description = "RDS endpoint hostname (포트 제외)"
  type        = string
}

variable "rds_db_name" {
  description = "RDS 데이터베이스 이름"
  type        = string
  default     = "hometax_db"
}

variable "rds_master_secret_arn" {
  description = "RDS manage_master_user_password가 생성한 Secrets Manager ARN (DMS 타겟 인증용)"
  type        = string
}

variable "onprem_db_host" {
  description = "온프레미스 PostgreSQL Primary IP (onpre remote state에서 자동 주입)"
  type        = string
}

variable "onprem_db_name" {
  description = "온프레미스 데이터베이스 이름"
  type        = string
  default     = "hometax_db"
}

variable "onprem_db_username" {
  description = "온프레미스 PostgreSQL 복제 사용자"
  type        = string
  default     = "hometax"
}

variable "onprem_db_password_ssm_path" {
  description = "온프레미스 DB 패스워드 SSM Parameter Store 경로 (1회 저장 후 자동 조회)"
  type        = string
  default     = "/hometax/onprem/db-password"
}

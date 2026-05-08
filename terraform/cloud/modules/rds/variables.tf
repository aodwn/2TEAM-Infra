variable "vpc_id" {
  description = "VPC ID where RDS is deployed"
  type        = string
}

variable "subnets" {
  description = "Database subnets for RDS subnet group"
  type        = list(string)
}

variable "onprem_cidr" {
  description = "Primary on-premise CIDR for DB access"
  type        = string
}

variable "onprem_cidr_secondary" {
  description = "Secondary on-premise CIDR"
  type        = string
  default     = ""
}

variable "tokyo_nat_gw_ip" {
  description = "Tokyo NAT Gateway EIP — RDS→온프레 역방향 DMS CDC 허용"
  type        = string
}

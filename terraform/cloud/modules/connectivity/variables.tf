variable "connectivity_mode" {
  description = "Connection mode: direct_connect, vpn, or peering"
  type        = string
}

variable "seoul_vpc_id" {
  description = "Seoul VPC ID"
  type        = string
}

variable "onprem_cidr" {
  description = "Primary On-premise CIDR"
  type        = string
}

variable "onprem_cidr_secondary" {
  description = "Secondary On-premise CIDR"
  type        = string
  default     = ""
}

variable "onprem_public_ip" {
  description = "On-premise Gateway IP or Tokyo Proxy VIP (EIP)"
  type        = string
  default     = ""
}

variable "onprem_vpc_id" {
  description = "On-premise Tokyo VPC ID for peering"
  type        = string
  default     = ""
}

variable "private_route_table_ids" {
  description = "List of private route table IDs"
  type        = list(string)
}

variable "database_route_table_ids" {
  description = "List of database route table IDs"
  type        = list(string)
}

# count에 length()를 쓰면 VPC output이 plan 시점에 미지수라 오류 발생
# → 개수를 별도 변수로 분리해서 plan 시점에 확정된 값 사용
variable "private_route_table_count" {
  description = "Number of private route tables (single_nat_gateway=true이면 1, AZ별이면 3)"
  type        = number
  default     = 1
}

variable "database_route_table_count" {
  description = "Number of database route tables (single_nat_gateway=true이면 1, AZ별이면 3)"
  type        = number
  default     = 1
}

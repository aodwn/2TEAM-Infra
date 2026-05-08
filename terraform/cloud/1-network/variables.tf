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

variable "connectivity_mode" {
  type    = string
  default = "peering"
  validation {
    condition     = contains(["direct_connect", "vpn", "peering"], var.connectivity_mode)
    error_message = "Valid modes: direct_connect, vpn, peering."
  }
}

variable "onprem_cidr" {
  type = string
}

variable "onprem_cidr_secondary" {
  type    = string
  default = ""
}

variable "onprem_public_ip" {
  type    = string
  default = ""
}

variable "onprem_vpc_id" {
  type    = string
  default = ""
}

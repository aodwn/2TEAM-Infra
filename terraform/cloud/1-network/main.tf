provider "aws" {
  region = var.aws_region
  default_tags {
    tags = {
      Project   = var.project_name
      Env       = "prod"
      ManagedBy = "terraform"
    }
  }
}

data "aws_caller_identity" "current" {}

# onpre remote state — Peering 모드 시 VPC ID / Proxy IP 자동 조회
data "terraform_remote_state" "onpre" {
  backend = "s3"
  config = {
    bucket = "2team-terraform-state"
    key    = "onpre/terraform.tfstate"
    region = "ap-northeast-1"
  }
}

locals {
  # try(): onpre state가 비어있거나 destroy 시 outputs 없을 때 fallback
  resolved_onprem_ip     = var.connectivity_mode != "direct_connect" ? try(data.terraform_remote_state.onpre.outputs.proxy_vip_public_ip, var.onprem_public_ip) : var.onprem_public_ip
  resolved_onprem_vpc_id = var.connectivity_mode == "peering" && var.onprem_vpc_id == "" ? try(data.terraform_remote_state.onpre.outputs.vpc_id, "") : var.onprem_vpc_id
}

module "s3" {
  source       = "../modules/s3"
  account_id   = data.aws_caller_identity.current.account_id
  project_name = var.project_name
}

module "ecr" {
  source       = "../modules/ecr"
  project_name = var.project_name
}

module "vpc" {
  source          = "../modules/vpc"
  cluster_name    = "${var.project_name}-eks-prod"
  vpc_cidr        = var.vpc_cidr
  logs_bucket_arn = module.s3.logs_bucket_arn
  depends_on      = [module.s3]
}

module "connectivity" {
  source = "../modules/connectivity"

  connectivity_mode        = var.connectivity_mode
  seoul_vpc_id             = module.vpc.vpc_id
  onprem_cidr              = var.onprem_cidr
  onprem_cidr_secondary    = var.onprem_cidr_secondary
  onprem_public_ip         = local.resolved_onprem_ip
  onprem_vpc_id            = local.resolved_onprem_vpc_id
  private_route_table_ids  = module.vpc.private_route_table_ids
  database_route_table_ids = module.vpc.database_route_table_ids
  private_route_table_count  = 1
  database_route_table_count = 0
}

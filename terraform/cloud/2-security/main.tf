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

# WAF는 반드시 us-east-1 (CloudFront 연동)
provider "aws" {
  alias  = "us_east_1"
  region = "us-east-1"
  default_tags {
    tags = {
      Project   = var.project_name
      Env       = "prod"
      ManagedBy = "terraform"
    }
  }
}

data "aws_caller_identity" "current" {}

# 1-network 레이어에서 S3 버킷 정보 조회
data "terraform_remote_state" "network" {
  backend = "s3"
  config = {
    bucket = "2team-terraform-state"
    key    = "cloud/network/terraform.tfstate"
    region = "ap-northeast-1"
  }
}

module "waf" {
  source       = "../modules/waf"
  project_name = var.project_name
  providers = {
    aws = aws.us_east_1
  }
}

module "cloudtrail" {
  source = "../modules/cloudtrail"

  project_name       = var.project_name
  logs_bucket_name   = data.terraform_remote_state.network.outputs.logs_bucket_name
  backup_bucket_name = data.terraform_remote_state.network.outputs.backup_bucket_name
}

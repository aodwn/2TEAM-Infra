# ==============================================================================
# main.tf
# Project  : Hybrid Cloud DR - Bare-Metal PoC (B2G)
# Purpose  : Terraform + AWS 프로바이더 부트스트랩 및 공통 로컬 변수
# ==============================================================================

terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    local = {
      source  = "hashicorp/local"
      version = "~> 2.0"
    }
  }

  # ---------------------------------------------------------------------------
  # 팀 협업용 원격 상태 백엔드 (S3 + DynamoDB Lock)
  # 버킷: 2team-terraform-state (도쿄 ap-northeast-1)
  # 구조: 2team-terraform-state/onpre/ , /cloud/ 폴더로 분리 관리
  # 최초 이전 시: terraform init -migrate-state
  # ---------------------------------------------------------------------------
  backend "s3" {
    bucket         = "2team-terraform-state"
    key            = "onpre/terraform.tfstate"   # 2team-terraform-state/onpre/
    region         = "ap-northeast-1"
    dynamodb_table = "2team-terraform-lock"
    encrypt        = true
  }
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = local.common_tags
  }
}

# ------------------------------------------------------------------------------
# 공통 로컬: provider default_tags를 통해 모든 리소스에 적용되는 공통 태그
# 개별 리소스는 이 위에 Name / Role 태그를 추가할 수 있습니다.
# ------------------------------------------------------------------------------
locals {
  common_tags = {
    Project     = var.project
    Environment = var.environment
    ManagedBy   = "Terraform"
    Owner       = "CloudInfraTeam"
  }
}

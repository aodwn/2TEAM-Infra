terraform {
  backend "s3" {
    bucket         = "2team-terraform-state"
    key            = "cloud/compute/terraform.tfstate"
    region         = "ap-northeast-1"
    dynamodb_table = "2team-terraform-lock"
    encrypt        = true
  }

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    local = {
      source  = "hashicorp/local"
      version = "~> 2.0"
    }
    null = {
      source  = "hashicorp/null"
      version = "~> 3.0"
    }
  }

  required_version = ">= 1.5.0"
}

data "aws_availability_zones" "available" {
  state = "available"
}

module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 5.0"

  name = "hometax-vpc-prod"
  cidr = var.vpc_cidr

  azs              = slice(data.aws_availability_zones.available.names, 0, 3)
  public_subnets   = ["172.20.0.0/24", "172.20.1.0/24", "172.20.2.0/24"]
  private_subnets  = ["172.20.10.0/24", "172.20.11.0/24", "172.20.12.0/24"]
  database_subnets = ["172.20.20.0/24", "172.20.21.0/24", "172.20.22.0/24"]

  enable_nat_gateway   = true
  single_nat_gateway   = true
  enable_dns_hostnames = true
  enable_dns_support   = true

  # Flow Logs → S3 (C-04 fix: CloudWatch → S3)
  enable_flow_log           = true
  flow_log_destination_type = "s3"
  flow_log_destination_arn  = var.logs_bucket_arn
  flow_log_traffic_type     = "ALL"

  public_subnet_tags = {
    "kubernetes.io/role/elb"                    = "1"
    "kubernetes.io/cluster/${var.cluster_name}" = "shared"
  }

  private_subnet_tags = {
    "kubernetes.io/role/internal-elb"           = "1"
    "kubernetes.io/cluster/${var.cluster_name}" = "shared"
    "karpenter.sh/discovery"                    = var.cluster_name
  }
}

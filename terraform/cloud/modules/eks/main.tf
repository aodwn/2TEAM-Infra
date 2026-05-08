data "aws_caller_identity" "current" {}

module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "~> 20.0"

  cluster_name    = var.cluster_name
  cluster_version = "1.30"

  vpc_id                   = var.vpc_id
  subnet_ids               = var.subnets
  control_plane_subnet_ids = var.subnets

  # Private endpoint only
  cluster_endpoint_public_access  = false
  cluster_endpoint_private_access = true

  enable_cluster_creator_admin_permissions = true

  # automation EC2 Role → EKS cluster-admin 권한 부여 (v20+ access_entries 방식)
  access_entries = {
    automation = {
      principal_arn = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/${var.automation_role_name}"
      policy_associations = {
        admin = {
          policy_arn = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
          access_scope = {
            type = "cluster"
          }
        }
      }
    }
  }

  cluster_addons = {
    vpc-cni = {
      most_recent = true
      # 노드 준비 전 설치 가능 (데몬셋)
      before_compute = true
    }
    coredns = {
      most_recent = true
      # 노드 Ready 후 설치 (파드 스케줄링 필요)
      configuration_values = jsonencode({ replicaCount = 2 })
    }
    kube-proxy = {
      most_recent    = true
      before_compute = true
    }
    aws-ebs-csi-driver = {
      most_recent              = true
      # EBS CSI는 노드가 완전히 Ready된 후 설치 — 타임아웃 방지
      resolve_conflicts_on_create = "OVERWRITE"
      resolve_conflicts_on_update = "OVERWRITE"
    }
  }

  cluster_security_group_additional_rules = {
    ingress_onprem = {
      description = "Allow API server access from on-prem CIDR"
      type        = "ingress"
      from_port   = 443
      to_port     = 443
      protocol    = "tcp"
      cidr_blocks = compact([var.onprem_cidr, var.onprem_cidr_secondary])
    }
  }

  node_security_group_additional_rules = {
    ingress_http_from_vpc = {
      description = "Allow HTTP from NLB to pod (CloudFront VPC Origin)"
      type        = "ingress"
      from_port   = 80
      to_port     = 80
      protocol    = "tcp"
      cidr_blocks = [var.vpc_cidr]
    }
    ingress_https_from_vpc = {
      description = "Allow HTTPS from NLB to pod (CloudFront VPC Origin)"
      type        = "ingress"
      from_port   = 443
      to_port     = 443
      protocol    = "tcp"
      cidr_blocks = [var.vpc_cidr]
    }
  }

  eks_managed_node_groups = {
    default = {
      instance_types = ["t3.xlarge"]
      min_size       = 2
      max_size       = 10
      desired_size   = 2

      block_device_mappings = {
        xvda = {
          device_name = "/dev/xvda"
          ebs = {
            volume_size = 100
            volume_type = "gp3"
          }
        }
      }

      # Required for Karpenter NodeRole
      iam_role_additional_policies = {
        AmazonSSMManagedInstanceCore       = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
        AmazonEBSCSIDriverPolicy           = "arn:aws:iam::aws:policy/service-role/AmazonEBSCSIDriverPolicy"
        AmazonEC2ContainerRegistryReadOnly = "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"
      }
    }
  }
}

# Karpenter IAM resources
module "karpenter" {
  source  = "terraform-aws-modules/eks/aws//modules/karpenter"
  version = "~> 20.0"

  cluster_name = module.eks.cluster_name

  enable_v1_permissions           = true
  enable_pod_identity             = true
  create_pod_identity_association = true

  # Pod Identity Association 네임스페이스 명시 (기본값 kube-system → karpenter)
  # Karpenter는 karpenter 네임스페이스에 설치되므로 반드시 일치시켜야 Pod Identity 동작
  namespace = "karpenter"

  node_iam_role_additional_policies = {
    AmazonSSMManagedInstanceCore = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
  }
}

# Karpenter EC2NodeClass securityGroupSelectorTerms 태그 자동 추가
# EC2NodeClass가 태그 기반으로 보안 그룹을 탐색하므로 클러스터 SG에 태그 필요
resource "aws_ec2_tag" "karpenter_sg_discovery" {
  resource_id = module.eks.cluster_security_group_id
  key         = "karpenter.sh/discovery"
  value       = var.cluster_name
}

# AWS Load Balancer Controller — Pod Identity 기반 IAM
# in-tree NLB 프로비저너는 SG를 붙일 수 없음 → AWS LBC 필수
resource "aws_iam_policy" "alb_controller" {
  name   = "${var.cluster_name}-alb-controller"
  policy = file("${path.module}/alb-controller-policy.json")
}

resource "aws_iam_role" "alb_controller" {
  name = "${var.cluster_name}-alb-controller"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "pods.eks.amazonaws.com" }
      Action    = ["sts:AssumeRole", "sts:TagSession"]
    }]
  })
}

resource "aws_iam_role_policy_attachment" "alb_controller" {
  role       = aws_iam_role.alb_controller.name
  policy_arn = aws_iam_policy.alb_controller.arn
}

resource "aws_eks_pod_identity_association" "alb_controller" {
  cluster_name    = module.eks.cluster_name
  namespace       = "kube-system"
  service_account = "aws-load-balancer-controller"
  role_arn        = aws_iam_role.alb_controller.arn
}

# nginx ingress는 automation-01에서 스크립트로 설치 (EKS private endpoint로 로컬 Terraform에서 helm 접근 불가)
# 설치 스크립트: k8s/scripts/setup-nginx-ingress.sh
#
# ★ 재구성 시 apply 순서 (nginx NLB가 없으면 data source 실패)
#   1) terraform apply -target=module.eks -target=module.rds -target=module.alb -target=module.dms -target=aws_ssm_parameter.onprem_db_password
#   2) automation-01: ./k8s/scripts/setup-nginx-ingress.sh
#   3) terraform apply (전체 — CloudFront VPC Origin 생성)
data "aws_lb" "ingress_nginx" {
  tags = {
    "service.k8s.aws/stack" = "ingress-nginx/ingress-nginx-controller"
  }
}

# nginx NLB 보안그룹 — CloudFront VPC Origin 연결 필수 요건
# CloudFront prefix list(45 entries × 2 ports = 90 rules)는 SG 기본 한도(60) 초과
# 내부 NLB는 VPC가 보안 경계이므로 0.0.0.0/0 허용
resource "aws_security_group" "nginx_nlb" {
  name        = "hometax-nginx-nlb-sg"
  description = "Security group for nginx ingress NLB (CloudFront VPC Origin required)"
  vpc_id      = var.vpc_id

  ingress {
    description = "HTTP from CloudFront VPC Origin"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description = "HTTPS from CloudFront VPC Origin"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "hometax-nginx-nlb-sg"
  }
}

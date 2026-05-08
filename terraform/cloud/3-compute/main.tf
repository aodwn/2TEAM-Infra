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


# 1-network 레이어에서 VPC, S3 정보 조회
data "terraform_remote_state" "network" {
  backend = "s3"
  config = {
    bucket = "2team-terraform-state"
    key    = "cloud/network/terraform.tfstate"
    region = "ap-northeast-1"
  }
}

# 2-security 레이어에서 WAF ARN 조회
data "terraform_remote_state" "security" {
  backend = "s3"
  config = {
    bucket = "2team-terraform-state"
    key    = "cloud/security/terraform.tfstate"
    region = "ap-northeast-1"
  }
}

# onpre remote state — Proxy VIP 조회 (Route53 Failover Primary 타겟)
data "terraform_remote_state" "onpre" {
  backend = "s3"
  config = {
    bucket = "2team-terraform-state"
    key    = "onpre/terraform.tfstate"
    region = "ap-northeast-1"
  }
}

locals {
  # network 레이어 outputs
  vpc_id           = data.terraform_remote_state.network.outputs.vpc_id
  private_subnets  = data.terraform_remote_state.network.outputs.private_subnets
  database_subnets = data.terraform_remote_state.network.outputs.database_subnets
  logs_bucket_name = data.terraform_remote_state.network.outputs.logs_bucket_name
  static_bucket_regional_domain_name = data.terraform_remote_state.network.outputs.static_bucket_regional_domain_name

  # security 레이어 outputs
  waf_web_acl_arn = data.terraform_remote_state.security.outputs.waf_web_acl_arn

  # onpre proxy IP (Route53 Primary 타겟)
  # try(): onpre state가 비어있거나 destroy 시 outputs 없을 때 빈 문자열로 fallback
  onprem_proxy_ip = try(data.terraform_remote_state.onpre.outputs.proxy_vip_public_ip, "")

  # onpre automation EC2 IAM Role 이름 — access_entries 연동
  # iam.tf가 생성한 실제 Role 이름을 자동 조회 (하드코딩 방지)
  automation_role_name = try(data.terraform_remote_state.onpre.outputs.automation_role_name, "Hybrid-Cloud-DR-automation-role")

  # 온프레미스 도쿄 VPC ID — Route53 Private Zone association용
  # automation EC2(도쿄 VPC)에서 internal.hometax.go.kr 조회 가능하게 함
  onprem_vpc_id = try(data.terraform_remote_state.onpre.outputs.vpc_id, "")
}

module "eks" {
  source = "../modules/eks"

  cluster_name          = "${var.project_name}-eks-prod"
  vpc_id                = local.vpc_id
  vpc_cidr              = var.vpc_cidr
  subnets               = local.private_subnets
  onprem_cidr           = var.onprem_cidr
  onprem_cidr_secondary = var.onprem_cidr_secondary
  automation_role_name  = local.automation_role_name
}


module "rds" {
  source = "../modules/rds"

  vpc_id                = local.vpc_id
  subnets               = local.database_subnets
  onprem_cidr           = var.onprem_cidr
  onprem_cidr_secondary = var.onprem_cidr_secondary
  tokyo_nat_gw_ip       = try(data.terraform_remote_state.onpre.outputs.nat_eip_public_ip, "13.230.244.216")
}

module "alb" {
  source = "../modules/alb"

  project_name   = var.project_name
  vpc_id         = local.vpc_id
  vpc_cidr       = var.vpc_cidr
  subnets        = local.private_subnets
  logs_bucket_id = local.logs_bucket_name
}

module "cloudfront" {
  source = "../modules/cloudfront"

  project_name                       = var.project_name
  waf_web_acl_arn                    = local.waf_web_acl_arn
  static_bucket_regional_domain_name = local.static_bucket_regional_domain_name
  alb_dns_name                       = module.alb.alb_dns_name
  nginx_nlb_arn                      = module.eks.nginx_nlb_arn
  nginx_nlb_dns_name                 = module.eks.nginx_nlb_dns_name

  # core-flow.site ACM 인증서 (us-east-1)
  acm_certificate_arn = "arn:aws:acm:us-east-1:867344474265:certificate/df8dd706-8403-4d41-9847-19598e35e617"
  domain_aliases      = ["core-flow.site"]
}

module "route53" {
  source = "../modules/route53"

  vpc_id                 = local.vpc_id
  alb_dns_name           = module.alb.alb_dns_name
  alb_zone_id            = module.alb.alb_zone_id
  onprem_target_ip       = local.onprem_proxy_ip
  onprem_vpc_id          = local.onprem_vpc_id
  cloudfront_domain_name = module.cloudfront.domain_name
}

# ------------------------------------------------------------------------------
# RDS / DMS 완료 후 후처리 자동화
#
# 1. configmap-failover.yaml 생성
#    - local_file 리소스로 직접 생성 (bash/Python/sed 불필요 — 크로스플랫폼 완전 호환)
#    - RDS 엔드포인트가 바뀔 때마다 자동 갱신 (content 변경 감지)
#
# 2. null_resource — cloud-cluster context로 kubectl apply (선택적 후처리)
#    - on_failure = continue: kubectl 실패(context 없음 등)해도 apply 블록 안 함
#
# 3. ansible/group_vars/all.yml rds_endpoint / dms_task_arn
#    - terraform apply 후 outputs 확인하여 수동 또는 CI 스크립트로 업데이트
#    - bash/Python/sed 기반 인-플레이스 수정은 크로스플랫폼(Windows/macOS/Linux)
#      경로·인터프리터·CRLF 차이로 신뢰성 보장 불가 → Terraform 범위 밖 처리
# ------------------------------------------------------------------------------
locals {
  rds_host = split(":", module.rds.endpoint)[0]
}

# configmap-failover.yaml — local_file로 직접 생성 (bash 없음)
resource "local_file" "configmap_failover" {
  filename        = "${path.root}/../../../k8s/prod/configmap-failover.yaml"
  file_permission = "0644"
  content         = <<-YAML
    # ────────────────────────────────────────────────────────────
    # ConfigMap — DR 전환용 (RDS 엔드포인트)
    # terraform apply (3-compute) 시 자동 생성. 직접 수정하지 마세요.
    # ────────────────────────────────────────────────────────────
    apiVersion: v1
    kind: ConfigMap
    metadata:
      name: app-config
      namespace: prod
    data:
      DB_HOST: "${local.rds_host}"
      DB_PORT: "5432"
      DB_NAME: "hometax_db"
      DB_SCHEMA: "public"
      APP_ENV: "production"
      APP_PORT: "8080"
      MANAGEMENT_ENDPOINTS: "health,info,prometheus"
    YAML

  depends_on = [module.rds]
}

# EKS app-secret 자동 갱신 — RDS 패스워드가 Secrets Manager에서 관리되므로
# destroy+apply 시 패스워드가 재생성됨 → kubectl secret을 자동으로 업데이트
resource "null_resource" "eks_app_secret" {
  triggers = {
    rds_secret_arn = module.rds.master_user_secret_arn
  }

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]
    on_failure  = continue
    command     = <<-EOT
      RDS_PASSWORD=$(aws secretsmanager get-secret-value \
        --secret-id ${module.rds.master_user_secret_arn} \
        --region ap-northeast-2 \
        --query SecretString --output text | python3 -c "import sys,json; print(json.load(sys.stdin)['password'])") \
      && kubectl --context cloud-cluster create secret generic app-secret \
        --from-literal=DB_USERNAME=hometax \
        --from-literal=DB_PASSWORD="$RDS_PASSWORD" \
        -n prod --dry-run=client -o yaml | kubectl --context cloud-cluster apply -f - \
      && echo "[app-secret] 갱신 완료" \
      || echo "[app-secret] 갱신 실패 — 수동 적용 필요"
    EOT
  }

  depends_on = [module.rds]
}

# cloud-cluster에 ConfigMap 적용 (kubectl) — 실패해도 apply 블록 안 함
resource "null_resource" "configmap_failover" {
  triggers = {
    configmap_content = local_file.configmap_failover.content
  }

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]
    on_failure  = continue
    command     = <<-EOT
      kubectl --context cloud-cluster \
        apply -f "${local_file.configmap_failover.filename}" -n prod \
        && echo "[configmap-failover] kubectl apply 완료" \
        || echo "[configmap-failover] kubectl apply 실패 — 수동 적용 필요"
    EOT
  }

  depends_on = [local_file.configmap_failover]
}

# ------------------------------------------------------------------------------
# SSM Parameter Store — 온프레미스 DB 패스워드 (서울 리전에 저장)
# DMS가 서울(ap-northeast-2)에서 실행되므로 SSM도 서울에 생성
# ------------------------------------------------------------------------------
resource "aws_ssm_parameter" "onprem_db_password" {
  name        = "/hometax/onprem/db-password"
  type        = "SecureString"
  value       = var.onprem_db_password
  description = "온프레미스 PostgreSQL hometax 유저 패스워드 (DMS CDC 소스 엔드포인트)"

  tags = {
    Name = "hometax-onprem-db-password"
  }
}

module "dms" {
  source = "../modules/dms"

  vpc_id                = local.vpc_id
  subnets               = local.private_subnets
  onprem_cidr           = var.onprem_cidr
  onprem_cidr_secondary = var.onprem_cidr_secondary

  # RDS 연동 — 패스워드는 Secrets Manager ARN으로 DMS가 직접 인증
  rds_security_group_id = module.rds.security_group_id
  rds_endpoint          = split(":", module.rds.endpoint)[0]
  rds_master_secret_arn = module.rds.master_user_secret_arn

  # 온프레미스 DB — IP는 onpre remote state 자동 참조, 패스워드는 SSM 자동 조회
  # try(): onpre state 미적용 시 plan 실패 방지 (다른 outputs와 동일한 패턴)
  onprem_db_host = try(data.terraform_remote_state.onpre.outputs.db_primary_private_ip, "")

  depends_on = [aws_ssm_parameter.onprem_db_password]
}

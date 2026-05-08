resource "aws_route53_zone" "private" {
  name = "internal.hometax.go.kr"
  vpc {
    vpc_id = var.vpc_id
  }

  # 온프레미스 도쿄 VPC에도 연결 — Peering 경계를 넘어 automation EC2에서 DNS 조회 가능
  # VPC Peering은 라우팅만 제공, DNS는 별도로 Zone association 필요
  dynamic "vpc" {
    for_each = var.onprem_vpc_id != "" ? [var.onprem_vpc_id] : []
    content {
      vpc_id     = vpc.value
      vpc_region = "ap-northeast-1"
    }
  }
}

# onpre IP가 확정된 경우에만 헬스체크 + PRIMARY 레코드 생성
# onpre state 미적용 / destroy 시에는 생성 skip
locals {
  onprem_ip_set = var.onprem_target_ip != "" ? 1 : 0
}

# 온프레미스(도쿄 HAProxy VIP) 헬스체크
# - 30초 간격 × 3회 실패(약 90초) 시 자동 DR 전환 트리거
# - Weighted 레코드에 붙여 Burst 분산 + 장애 자동 전환 동시 지원
resource "aws_route53_health_check" "onprem" {
  count             = local.onprem_ip_set
  ip_address        = var.onprem_target_ip
  port              = 443
  type              = "HTTPS"
  resource_path     = "/actuator/health"
  failure_threshold = "3"
  request_interval  = "30"

  tags = {
    Name = "hometax-onprem-health-check"
  }
}

# 온프레미스 레코드 — Weighted + Health Check
# weight 조정 방법:
#   평상시 Burst 없음 : onprem=100 / cloud=0
#   시나리오1 Burst   : onprem=70  / cloud=30  (HPA MaxReplicas 도달 시)
#   시나리오2 DR      : 헬스체크 실패 시 자동으로 cloud 100% 전환
resource "aws_route53_record" "onprem" {
  count   = local.onprem_ip_set
  zone_id = aws_route53_zone.private.zone_id
  name    = "api.internal.hometax.go.kr"
  type    = "A"

  set_identifier  = "onpremise"
  health_check_id = aws_route53_health_check.onprem[0].id

  weighted_routing_policy {
    weight = 100
  }

  records = [var.onprem_target_ip]
  ttl     = 30
}

# 클라우드 레코드 — Weighted (평상시 weight=0, Burst/DR 시 증가)
# 헬스체크 없음 → 온프레미스 레코드가 제외되면 자동으로 100% 수신
resource "aws_route53_record" "alb" {
  zone_id = aws_route53_zone.private.zone_id
  name    = "api.internal.hometax.go.kr"
  type    = "A"

  set_identifier = "cloud"

  weighted_routing_policy {
    weight = 0
  }

  alias {
    name                   = var.alb_dns_name
    zone_id                = var.alb_zone_id
    evaluate_target_health = true
  }
}

# ==============================================================================
# 퍼블릭 존 — core-flow.site 가중치 레코드
#
# burst.sh가 AWS CLI로 weight를 동적으로 변경하는 레코드의 초기 상태를 Terraform으로 관리.
# 초기값: onprem=100 / cloud=0
# Burst 시: burst.sh가 onprem=70 / cloud=30 으로 변경
# DR 시:   헬스체크 실패 → onprem 레코드 제외 → cloud 100% 자동 수신
# ==============================================================================

# 온프레미스 헬스체크 (퍼블릭 — HAProxy EIP)
resource "aws_route53_health_check" "onprem_public" {
  count             = local.onprem_ip_set
  ip_address        = var.onprem_target_ip
  fqdn              = var.public_domain
  port              = 443
  type              = "HTTPS"
  resource_path     = "/actuator/health"
  failure_threshold = "3"
  request_interval  = "30"

  tags = {
    Name = "hometax-onprem-public-health-check"
  }
}

# 온프레미스 레코드 — core-flow.site (Weighted + Health Check)
resource "aws_route53_record" "onprem_public" {
  count   = local.onprem_ip_set
  zone_id = var.public_hosted_zone_id
  name    = var.public_domain
  type    = "A"

  set_identifier  = "onpremise"
  health_check_id = aws_route53_health_check.onprem_public[0].id

  weighted_routing_policy {
    weight = 100
  }

  records = [var.onprem_target_ip]
  ttl     = 30
}

# 클라우드 레코드 — core-flow.site (Weighted, 초기 weight=0)
# CloudFront를 alias 대상으로 사용 (CloudFront zone ID는 AWS 고정값)
resource "aws_route53_record" "cloud_public" {
  zone_id = var.public_hosted_zone_id
  name    = var.public_domain
  type    = "A"

  set_identifier = "cloud"

  weighted_routing_policy {
    weight = 0
  }

  alias {
    name                   = var.cloudfront_domain_name
    zone_id                = "Z2FDTNDATAQYW2"
    evaluate_target_health = true
  }

  # burst.sh가 Burst/DR 시 weight를 동적으로 변경하므로 Terraform이 덮어쓰지 않도록
  lifecycle {
    ignore_changes = [weighted_routing_policy]
  }
}

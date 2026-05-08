# ==============================================================================
# proxy-01 Route53 DNS-01 Challenge용 IAM
# 목적: Let's Encrypt 인증서를 DNS-01 방식으로 발급/갱신 (certbot --dns-route53)
# 수동으로 만들어진 리소스를 import로 흡수
#
# import 명령:
#   terraform import aws_iam_role.proxy_route53 ec2-proxy-route53-role
#   terraform import aws_iam_role_policy.proxy_route53 ec2-proxy-route53-role:route53-dns-challenge
#   terraform import aws_iam_instance_profile.proxy_route53 ec2-proxy-route53-role
# ==============================================================================

# Hosted Zone 조회 (ARN 하드코딩 회피)
data "aws_route53_zone" "core_flow" {
  name         = "core-flow.site."
  private_zone = false
}

# EC2가 이 Role을 assume할 수 있도록 허용
resource "aws_iam_role" "proxy_route53" {
  name = "ec2-proxy-route53-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect    = "Allow"
        Principal = { Service = "ec2.amazonaws.com" }
        Action    = "sts:AssumeRole"
      }
    ]
  })

  tags = {
    Project     = var.project
    Environment = var.environment
    Purpose     = "letsencrypt-dns01"
  }
}

# Route53 권한 (inline policy)
# ListHostedZones / GetChange 는 Resource 수준 제한 불가 (AWS 제약) → * 사용
# 실제 변경 권한은 특정 HostedZone ARN으로 스코프
resource "aws_iam_role_policy" "proxy_route53" {
  name = "route53-dns-challenge"
  role = aws_iam_role.proxy_route53.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "Route53ListZones"
        Effect = "Allow"
        Action = [
          "route53:ListHostedZones",
          "route53:GetChange"
        ]
        Resource = "*"
      },
      {
        Sid    = "Route53ChangeRecord"
        Effect = "Allow"
        Action = [
          "route53:ChangeResourceRecordSets",
          "route53:ListResourceRecordSets"
        ]
        Resource = data.aws_route53_zone.core_flow.arn
      },
      {
        Sid    = "EC2EIPFailover"
        Effect = "Allow"
        Action = [
          "ec2:AssociateAddress",
          "ec2:DisassociateAddress",
          "ec2:DescribeAddresses",
          "ec2:DescribeInstances"
        ]
        Resource = "*"
      }
    ]
  })
}

# EC2 인스턴스에 부착할 Instance Profile
resource "aws_iam_instance_profile" "proxy_route53" {
  name = "ec2-proxy-route53-role"
  role = aws_iam_role.proxy_route53.name
}

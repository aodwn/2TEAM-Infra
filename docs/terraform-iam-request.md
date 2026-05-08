# [요청] proxy-01 IAM Role — Terraform 코드화 및 import

> 수신: Terraform 담당자
> 작성: 인프라팀 (HAProxy 세팅 담당)
> 브랜치: `feat/haproxy-setup`
> 관련 작업: HAProxy + Let's Encrypt DNS-01 (Route53)

---

## 1. 요청 요약

HAProxy(proxy-01)에서 Let's Encrypt 인증서를 **DNS-01 challenge**로 발급·갱신하기 위해 Route53 API 권한이 필요합니다. 현재는 **AWS 콘솔에서 수동으로** IAM Role/Policy/InstanceProfile을 생성하여 `proxy[0]` 인스턴스에 붙여 둔 상태이며, 이를 **Terraform으로 코드화** + **기존 리소스 import**로 흡수해주시기 바랍니다.

작업 규모는 리소스 3개 + 기존 `aws_instance.proxy[0]`에 한 줄 추가 + import 3건입니다.

---

## 2. 현재 상태 (수동 생성된 리소스)

AWS 콘솔(ap-northeast-1)에서 아래 이름 그대로 만들어져 있습니다. 이름이 일치해야 import가 깔끔하게 됩니다.

| 리소스 종류 | 이름 | 비고 |
|---|---|---|
| IAM Role | `ec2-proxy-route53-role` | Trusted entity: EC2 service |
| IAM Role Policy (inline) | `route53-dns-challenge` | 아래 JSON과 동일 |
| IAM Instance Profile | `ec2-proxy-route53-role` | Role과 동일 이름 |
| EC2 연결 | `aws_instance.proxy[0]` 에 Instance Profile 연결 | HAProxy Primary |

### 2.1 현재 inline policy JSON

Route53 Hosted Zone ID: **`Z09820660230ZTW2W1CRL`** (domain: `core-flow.site`)

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "Route53ListZones",
      "Effect": "Allow",
      "Action": [
        "route53:ListHostedZones",
        "route53:GetChange"
      ],
      "Resource": "*"
    },
    {
      "Sid": "Route53ChangeRecord",
      "Effect": "Allow",
      "Action": [
        "route53:ChangeResourceRecordSets",
        "route53:ListResourceRecordSets"
      ],
      "Resource": "arn:aws:route53:::hostedzone/Z09820660230ZTW2W1CRL"
    }
  ]
}
```

> `ListHostedZones` / `GetChange`는 Resource 수준에서 제한할 수 없어 `*`입니다 (AWS 공식 제약). 실제 변경 권한은 특정 HostedZone ARN으로 스코프되어 있으므로 원칙적으로 최소권한입니다.

---

## 3. 필요한 이유 (배경)

- HAProxy가 `core-flow.site` TLS 종단을 담당 → 인증서 필요
- DNS-01 challenge를 쓰는 이유:
  - proxy-01은 퍼블릭 서브넷이지만 Let's Encrypt의 HTTP-01 콜백을 받으려면 80 포트를 HAProxy 재구성 중에 열어둬야 해서 운영 복잡도 증가
  - DNS-01은 Route53 API만 있으면 되고, 갱신 시 HAProxy 무중단 reload로 끝남
- certbot 실행 계정이 EC2 instance metadata에서 IAM Role credentials를 가져와 Route53 TXT 레코드를 생성/삭제
- 발급 명령: `certbot certonly --dns-route53 -d core-flow.site` (ansible/13_install-haproxy.yml 참조)

---

## 4. Terraform 코드 (권장 구조)

파일은 기존 레이아웃을 따라 `terraform/onpre/instances.tf` 하단 또는 신규 `terraform/onpre/iam_proxy.tf`로 분리해도 됩니다. 네이밍·스타일은 팀 컨벤션에 맞춰 조정 부탁드립니다.

```hcl
# ──────────────────────────────────────────────────────────────
# proxy-01 Route53 DNS-01 Challenge용 IAM
# 목적: Let's Encrypt 인증서를 DNS-01 방식으로 발급/갱신
# 수동으로 만들어진 리소스를 import로 흡수
# ──────────────────────────────────────────────────────────────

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
        Effect = "Allow"
        Principal = { Service = "ec2.amazonaws.com" }
        Action = "sts:AssumeRole"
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
      }
    ]
  })
}

# EC2 인스턴스에 부착할 Instance Profile
resource "aws_iam_instance_profile" "proxy_route53" {
  name = "ec2-proxy-route53-role"
  role = aws_iam_role.proxy_route53.name
}
```

### 4.1 `aws_instance.proxy[0]`에 한 줄 추가

`terraform/onpre/instances.tf`의 `resource "aws_instance" "proxy"` (line 236~) 블록에 **단 한 줄** 추가:

```hcl
resource "aws_instance" "proxy" {
  count = 2

  ami                         = var.ami_id
  instance_type               = var.proxy_instance_type
  subnet_id                   = count.index == 0 ? aws_subnet.proxy_a.id : aws_subnet.proxy_c.id
  key_name                    = var.key_pair_name
  vpc_security_group_ids      = [aws_security_group.proxy.id]
  associate_public_ip_address = false

  # ↓↓↓ 추가: proxy[0]만 Route53 Instance Profile 부착 ↓↓↓
  iam_instance_profile = count.index == 0 ? aws_iam_instance_profile.proxy_route53.name : null

  user_data = local.userdata_base
  # ... (이하 기존 동일)
}
```

> 현재는 proxy-01(primary)에만 HAProxy가 실제로 돌고 있으므로 `count.index == 0` 조건부로 붙였습니다. 추후 proxy-02도 Active-Active로 확장하면 조건 없이 둘 다 붙이면 됩니다.

---

## 5. 기존 수동 리소스 import

`terraform plan` 하면 "이미 존재함" 에러가 나므로 먼저 import:

```bash
cd terraform/onpre

# 1) IAM Role
terraform import aws_iam_role.proxy_route53 ec2-proxy-route53-role

# 2) IAM Role Policy (형식: <role-name>:<policy-name>)
terraform import aws_iam_role_policy.proxy_route53 ec2-proxy-route53-role:route53-dns-challenge

# 3) IAM Instance Profile
terraform import aws_iam_instance_profile.proxy_route53 ec2-proxy-route53-role
```

import 후:

```bash
terraform plan
```

- **기대 결과**: `aws_iam_role`, `aws_iam_role_policy`, `aws_iam_instance_profile` 3개는 "No changes" (또는 태그만 차이)가 이상적
- `aws_instance.proxy[0]`은 `iam_instance_profile` 추가분만 diff로 나와야 함 — **instance 재생성(`-/+ destroy then create`)이 뜨면 중단하고 확인 바랍니다.** (AWS 상 `associate_iam_instance_profile` API로 in-place 적용됨이 정상)

---

## 6. 검증 방법

Terraform apply 후 proxy-01에서 (배스천 경유):

```bash
# 1) Instance Metadata에서 Role이 잡히는지
curl -s http://169.254.169.254/latest/meta-data/iam/security-credentials/
# → ec2-proxy-route53-role

# 2) AWS CLI로 Route53 API 호출 (설치되어 있다면)
aws route53 list-hosted-zones --query 'HostedZones[?Name==`core-flow.site.`].Id'
# → /hostedzone/Z09820660230ZTW2W1CRL

# 3) certbot 갱신 테스트 (dry-run, 실제 발급 X)
sudo certbot renew --dry-run
# → "Simulating renewal of an existing certificate for core-flow.site" 성공
```

---

## 7. 완료 후 알림

위 3가지가 모두 성공하면 인프라팀(HAProxy 담당)에게 알려주세요. 이후 ansible `13_install-haproxy.yml`을 재실행해도 동일하게 동작하는지 최종 확인합니다.

---

## 8. 참고 — 관련 파일 목록

| 파일 | 역할 |
|---|---|
| `ansible/13_install-haproxy.yml` | certbot + HAProxy 설치 playbook (DNS-01 challenge 사용) |
| `ansible/templates/haproxy.cfg.j2` | HAProxy 설정 템플릿 |
| `ansible/templates/haproxy-renew-hook.sh.j2` | 갱신 후 PEM 재조립 + HAProxy reload |
| `docs/haproxy_guide.md` | HAProxy 운영 가이드 (아키텍처, 갱신, 트러블슈팅) |
| `terraform/onpre/instances.tf` | `aws_instance.proxy` 리소스 정의 (line 236~) |

궁금한 점은 `#infra` 채널로 편하게 질문 주세요. 감사합니다.

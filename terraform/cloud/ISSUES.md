# Cloud Terraform 코드 이슈 리포트
## 점검 기준: PLAN.md v3 + 온프레미스(도쿄) 연동 정합성
## 점검일: 2026-04-08

---

## 기존 AWS 리소스 현황 (2026-04-08 확인)

### S3 버킷 (이미 생성됨)

| 버킷명 | 리전 | 생성일 | 용도 매핑 | 처리 방법 |
|--------|------|--------|---------|---------|
| `2team-hometax-db` | 서울 (ap-northeast-2) | 2026-04-03 | DB 백업 버킷 | `terraform import` 필요 |
| `2team-hometax-storage` | 서울 (ap-northeast-2) | 2026-04-01 | 정적 자산 버킷 | `terraform import` 필요 |
| `2team-hometax-tfstate` | 도쿄 (ap-northeast-1) | 2026-04-01 | 온프레미스 state | 사용 안 함 (onpre용) |
| `2team-terraform-state` | 도쿄 (ap-northeast-1) | 2026-04-08 | **클라우드 state 버킷** | `backend.tf`에 반영 완료 |

### 반영된 변경 사항

- **`backend.tf`**: `2team-hometax-terraform-state` (도쿄) 버킷으로 주석 해제 + 활성화, `required_version >= 1.5.0` 추가
- **`modules/s3/main.tf`**: 버킷명을 기존 버킷과 일치하도록 수정
  - backup: `nts-db-backup-2team-{account}` → `2team-hometax-db`
  - static: `hometax-static-prod-{account}` → `2team-hometax-storage`
  - logs: `hometax-logs-prod-{account}` → `2team-hometax-logs` (신규 생성)

### 배포 전 필수 Import 명령

기존 버킷을 Terraform state에 등록하지 않으면 `BucketAlreadyOwnedByYou` 에러 발생.

```bash
# terraform init 완료 후 실행
terraform import module.s3.aws_s3_bucket.backup 2team-hometax-db
terraform import module.s3.aws_s3_bucket.static 2team-hometax-storage
```

### DynamoDB Lock 테이블 생성 필요 (state 버킷은 도쿄)

```bash
aws dynamodb create-table \
  --table-name hometax-terraform-lock \
  --attribute-definitions AttributeName=LockID,AttributeType=S \
  --key-schema AttributeName=LockID,KeyType=HASH \
  --billing-mode PAY_PER_REQUEST \
  --region ap-northeast-1
```

### ansible/group_vars/all.yml 수정 필요

```yaml
# 현재 (불일치)
s3_bucket: "nts-db-backup-2team"

# 수정 필요
s3_bucket: "2team-hometax-db"
```

---

## 요약

| 심각도 | 건수 |
|--------|------|
| 🔴 Critical (배포 불가 / 기능 미동작) | 6건 |
| 🟠 High (요구사항 불충족) | 8건 |
| 🟡 Medium (운영 리스크) | 7건 |
| 🔵 Low (개선 권장) | 5건 |

---

## 🔴 Critical

### [C-01] CloudFront → Internal ALB 직접 연결 불가

**파일**: `modules/cloudfront/main.tf`

**문제**:
```hcl
origin {
  domain_name = var.alb_dns_name   # Internal ALB DNS
  custom_origin_config {
    origin_protocol_policy = "http-only"
  }
}
```
ALB가 `internal = true`(프라이빗 서브넷)로 배포되어 있어, CloudFront가 공인 인터넷에서 ALB DNS에 직접 접근이 불가능합니다. CloudFront는 AWS 퍼블릭 네트워크에서 동작하므로 Internal ALB에는 라우팅되지 않습니다.

**해결 방법 (택 1)**:
1. **CloudFront VPC Origin** (권장): `aws_cloudfront_vpc_origin` 리소스 사용 → Internal ALB 직접 연결 지원 (2024년 출시 기능) -추가비용없음
2. **ALB를 public으로 전환** + SG를 CloudFront Prefix List만 허용

**영향**: CloudFront → ALB 트래픽 전체 불통. 배포 후 실질적 동작 불가.

---

### [C-02] ALB에 Listener 및 Target Group 미정의

**파일**: `modules/alb/main.tf`

**문제**: `aws_lb` 리소스만 있고 Listener(80/443)와 Target Group이 없습니다. EKS 파드로 트래픽을 포워딩하는 규칙이 없으므로 ALB가 실질적으로 동작하지 않습니다.

**추가 필요 리소스**:
```hcl
resource "aws_lb_listener" "https" { ... }
resource "aws_lb_target_group" "eks" {
  health_check { path = "/actuator/health" }
}
```

---

### [C-03] WAF Managed Rule 2개 누락 + Rate-based Rule 미적용

**파일**: `modules/waf/main.tf`

**문제**: PLAN 및 요구사항 대비 누락:
- `AWSManagedRulesSQLiRuleSet` 미적용
- `AWSManagedRulesKnownBadInputsRuleSet` 미적용
- Rate-based rule (2000 req/5min per IP) 미적용
- WAF 로깅 (S3 + CloudWatch Logs) 미설정

현재 `AWSManagedRulesCommonRuleSet` 1개만 적용되어 있음.

---

### [C-04] VPC Flow Log가 S3 대신 CloudWatch로 설정됨

**파일**: `modules/vpc/main.tf`

**문제**:
```hcl
create_flow_log_cloudwatch_log_group = true
create_flow_log_cloudwatch_iam_role  = true
```
PLAN 및 요구사항: Flow Log → S3 저장. CloudWatch 기반으로 설정되어 있어 로그 보관 비용 및 CSAP 감사 요건 불일치.

**수정**:
```hcl
flow_log_destination_type = "s3"
flow_log_destination_arn  = module.s3.logs_bucket_arn
```

---

### [C-05] VPN 모드에서도 VGW Route Propagation이 항상 실행됨

**파일**: `modules/connectivity/main.tf`

**문제**: Peering 모드일 때도 VGW가 항상 생성되고 Route Propagation이 실행됩니다. Peering 모드에서는 VGW Route Propagation이 Peering Route와 충돌하거나 불필요한 리소스가 생성됩니다.

```hcl
# 현재: 항상 생성
resource "aws_vpn_gateway" "vgw" { vpc_id = var.seoul_vpc_id }

# 수정: DX/VPN 모드에서만 생성
resource "aws_vpn_gateway" "vgw" {
  count  = var.connectivity_mode != "peering" ? 1 : 0
  vpc_id = var.seoul_vpc_id
}
```

---

### [C-06] RDS DB 패스워드 평문 State 저장

**파일**: `modules/rds/main.tf`

**문제**:
```hcl
resource "random_password" "db_password" { ... }
resource "aws_db_instance" "main" {
  password = random_password.db_password.result  # State에 평문 저장
}
```
Terraform state 파일에 DB 패스워드가 평문으로 저장됩니다. CSAP 보안 요건 위반.

**수정**: AWS Secrets Manager로 관리
```hcl
resource "aws_secretsmanager_secret" "db_password" { ... }
resource "aws_db_instance" "main" {
  manage_master_user_password = true  # RDS 자체 Secrets Manager 연동
}
```

---

## 🟠 High

### [H-01] EKS Node Group 사양이 요구사항과 불일치

**파일**: `modules/eks/main.tf`

| 항목 | 요구사항 | 현재 코드 |
|------|---------|---------|
| Instance Type | m5.xlarge | m5.large |
| Min Size | 2 | 1 |
| Desired Size | 3 | 2 |
| Max Size | 10 | 3 |
| Disk Size | 100GB gp3 | 미설정 (기본값) |

---

### [H-02] EKS Add-on 미정의

**파일**: `modules/eks/main.tf`

요구사항 대비 누락된 Add-on:
```hcl
# 추가 필요
cluster_addons = {
  vpc-cni            = { most_recent = true }
  coredns            = { most_recent = true }
  kube-proxy         = { most_recent = true }
  aws-ebs-csi-driver = { most_recent = true }
}
```

---

### [H-03] RDS Parameter Group 미적용

**파일**: `modules/rds/main.tf`

요구사항:
- `max_connections = 500`
- `log_min_duration_statement = 1000`

현재 Parameter Group 미정의. 기본 파라미터 그룹 사용 중.

```hcl
resource "aws_db_parameter_group" "main" {
  name   = "hometax-pg15"
  family = "postgres15"
  parameter {
    name  = "max_connections"
    value = "500"
  }
  parameter {
    name  = "log_min_duration_statement"
    value = "1000"
  }
}
```

---

### [H-04] RDS Enhanced Monitoring 및 Performance Insights 미설정

**파일**: `modules/rds/main.tf`

누락 항목:
```hcl
# Enhanced Monitoring (60s interval)
monitoring_interval = 60
monitoring_role_arn = aws_iam_role.rds_monitoring.arn

# Performance Insights (7일 보관)
performance_insights_enabled          = true
performance_insights_retention_period = 7
```

---

### [H-05] S3 버킷 보안 설정 전체 미적용

**파일**: `modules/s3/main.tf`

3개 버킷 모두 아래 항목 누락:
- `aws_s3_bucket_public_access_block` (Public Access 차단)
- `aws_s3_bucket_server_side_encryption_configuration` (SSE-S3 또는 KMS)
- `aws_s3_bucket_logging` (접근 로그)

CSAP 인증 필수 요건.

---

### [H-06] Route53 Private Zone 도메인명 불일치

**파일**: `modules/route53/main.tf`

| 항목 | PLAN 명시 | 현재 코드 |
|------|----------|---------|
| 도메인 | `internal.hometax.go.kr` | `hometax.internal` |
| Health Check 경로 | `/actuator/health` | `/health` |

`/actuator/health`는 Spring Boot Actuator 표준 엔드포인트이며 온프레미스 앱과 일치해야 합니다.

---

### [H-07] Route53 DNS Failover 미구현

**파일**: `modules/route53/main.tf`

현재: 단순 Alias 레코드 1개만 있음.

PLAN 요구사항:
- **Primary**: 온프레미스(도쿄) HAProxy VIP → Failover Routing Policy
- **Secondary**: 서울 ALB → Failover Routing Policy
- 온프레미스 장애 감지 시 자동으로 서울로 전환

DR 핵심 기능이 미구현 상태입니다.

---

### [H-08] CloudFront Price Class 불일치

**파일**: `modules/cloudfront/main.tf`

| 항목 | PLAN 명시 | 현재 코드 |
|------|----------|---------|
| Price Class | `PriceClass_200` | `PriceClass_All` |

`PriceClass_All`은 전 세계 엣지를 사용하므로 비용이 증가합니다. PLAN은 아시아 포함 `PriceClass_200`으로 명시.

---

## 🟡 Medium

### [M-01] outputs.tf 누락 항목 다수

**파일**: `outputs.tf`

현재 출력: `ecr_frontend_url`, `ecr_backend_url`, `rds_endpoint` 3개만.

PLAN 명시 및 후처리 스크립트에 필요한 누락 출력:
```hcl
output "vpc_id"                { ... }
output "alb_dns_name"          { ... }
output "cloudfront_domain"     { ... }
output "eks_cluster_endpoint"  { ... }
output "eks_cluster_name"      { ... }
output "s3_backup_bucket_name" { ... }
output "s3_logs_bucket_name"   { ... }
output "vpn_connection_id"     { ... }  # VPN 모드 터널 설정용
output "vgw_id"                { ... }  # Direct Connect 연결용
```

---

### [M-02] backend.tf Remote State 주석 처리 상태

**파일**: `backend.tf`

```hcl
/*
backend "s3" {
  bucket = "hometax-terraform-state-YOUR_ACCOUNT_ID"  # 계정 ID 미입력
  ...
}
*/
```

실제 배포 시 주석 해제 + 계정 ID 입력 필요. 현재 로컬 state 사용 중 → 팀 협업 및 state 잠금 불가.

---

### [M-03] onprem_public_ip placeholder 값 사용 중

**파일**: `terraform.tfvars`

```hcl
onprem_public_ip = "52.192.x.x"  # 실제 값 미입력
```

VPN 모드 적용 시 CGW 생성에 실패합니다. 도쿄 terraform output(`proxy_vip_public_ip`) 값으로 교체 필요.

---

### [M-04] CloudFront Custom Error Response 미설정

**파일**: `modules/cloudfront/main.tf`

요구사항: 502, 503 에러 → S3 maintenance 페이지 표시.
현재 미설정. 백엔드 장애 시 CloudFront 기본 에러 페이지 노출.

```hcl
custom_error_response {
  error_code         = 502
  response_code      = 503
  response_page_path = "/maintenance.html"
}
```

---

### [M-05] ECR KMS 암호화 미적용

**파일**: `modules/ecr/main.tf`

```hcl
# 현재: 암호화 설정 없음 (AES256 기본)

# 추가 필요
encryption_configuration {
  encryption_type = "KMS"
  kms_key         = aws_kms_key.ecr.arn
}
```

CSAP 환경에서 컨테이너 이미지 암호화는 권장 사항.

---

### [M-06] ALB deletion_protection 비활성화

**파일**: `modules/alb/main.tf`

```hcl
enable_deletion_protection = false  # 운영 환경 위험
```

프로덕션 환경에서는 `true`로 설정 필요.

---

### [M-07] CloudTrail / AWS Config 미구현

요구사항 및 CSAP 인증 필수 항목:
- CloudTrail (멀티리전, S3 저장)
- AWS Config (규정 준수 기록)

별도 모듈 또는 리소스로 추가 필요.

---

## 🔵 Low

### [L-01] terraform 버전 제약 미설정

**파일**: `backend.tf`

```hcl
terraform {
  required_providers {
    aws = { version = "~> 5.0" }
  }
  # required_version 누락
}
```

**추가 권장**:
```hcl
required_version = ">= 1.5.0"
```

---

### [L-02] Default Tags 미설정

**파일**: `main.tf`

온프레미스 Terraform은 `default_tags`로 모든 리소스에 자동 태그를 적용하지만, 클라우드 Terraform에는 없음.

```hcl
provider "aws" {
  region = var.aws_region
  default_tags {
    tags = {
      Project   = "hometax"
      Env       = "prod"
      ManagedBy = "terraform"
    }
  }
}
```

---

### [L-03] EKS Kubernetes 버전 불일치 ✅ PLAN 업데이트 완료

**파일**: `modules/eks/main.tf`

| 항목 | 기존 PLAN | 현재 코드 | 결정 |
|------|----------|---------|------|
| K8s 버전 | 1.29 | **1.30** | **코드 기준으로 PLAN 반영** |

PLAN.md에 EKS 버전이 별도 명시된 섹션이 없음을 확인. 1.30이 1.29보다 최신이므로 코드(1.30)를 정상 버전으로 유지하고 ISSUES.md를 업데이트함.

---

### [L-04] VPC Flow Log S3 Bucket ARN output 누락

**파일**: `modules/s3/outputs.tf`

`modules/vpc/main.tf`에서 Flow Log를 S3로 수정 시 버킷 ARN이 필요하지만 현재 S3 모듈에서 ARN을 출력하지 않음.

```hcl
output "logs_bucket_arn" {
  value = aws_s3_bucket.logs.arn
}
```

---

### [L-05] 온프레미스 Terraform 수정 사항 추적 문서

VPN 모드 사용 시 도쿄 onpre terraform에 필요한 수정 사항:

#### VPN 모드 전용 (connectivity_mode = "vpn")

| 항목 | 파일 | 수정 내용 | 상태 |
|------|------|---------|------|
| Proxy SG UDP 500 Inbound | `terraform/onpre/security_groups.tf` | automation SG → proxy SG UDP 500 허용 | ❌ 미적용 |
| Proxy SG UDP 4500 Inbound | `terraform/onpre/security_groups.tf` | automation SG → proxy SG UDP 4500 허용 | ❌ 미적용 |
| strongSwan 설치 | `terraform/onpre/instances.tf` | proxy userdata에 strongSwan 설치 스크립트 추가 | ❌ 미적용 |
| Route Table 추가 | `terraform/onpre/vpc.tf` 또는 콘솔 | `172.20.0.0/16 → strongSwan ENI` 경로 추가 | ❌ 미적용 |

#### Peering 모드 전용 (connectivity_mode = "peering")

| 항목 | 파일 | 수정 내용 | 상태 |
|------|------|---------|------|
| Peering Accepter | `terraform/onpre/vpc.tf` | `aws_vpc_peering_connection_accepter` 추가 | ❌ 미적용 |
| 도쿄 Route Table | `terraform/onpre/vpc.tf` | `172.20.0.0/16 → Peering Connection` 경로 추가 | ❌ 미적용 |

---

## 온프레미스 연동 정합성 체크

| 항목 | 온프레미스(도쿄) | 클라우드(서울) | 정합 여부 |
|------|--------------|-------------|---------|
| DB 이름 | `hometax_db` (all.yml) | `hometax_db` (rds/main.tf) | ✅ |
| DB 유저 | `hometax` (all.yml) | `hometax` (rds/main.tf) | ✅ |
| DB 포트 | `5432` (all.yml) | `5432` (rds/main.tf) | ✅ |
| RDS 식별자 | `seoul-dr-replica` (failover.sh) | `seoul-dr-replica` (rds/main.tf) | ✅ |
| S3 버킷명 | `nts-db-backup-2team` (all.yml) | `nts-db-backup-2team-{account}` (s3/main.tf) | ⚠️ 버킷명 suffix 불일치 |
| ECR 이미지 경로 | `10.0.40.111/nts-dr/...` (values-dr.yaml) | `nts-dr/frontend` (ecr/main.tf) | ⚠️ 후처리 스크립트 실행 전까지 불일치 |
| failover.sh context | `seoul-cluster` | EKS 클러스터 이름: `hometax-eks-prod` | ⚠️ kubeconfig alias 수동 지정 필요 |
| VPN CGW IP | 도쿄 Proxy VIP EIP (실행 전 미확인) | `52.192.x.x` (placeholder) | ❌ 실제 값 미입력 |
| 도쿄 SG (VPN용) | UDP 500/4500 Ingress 없음 | — | ❌ onpre 수정 필요 |

---

## 수정 우선순위 로드맵

### Phase 1 — 배포 전 필수 (Critical)
1. [C-01] CloudFront VPC Origin 또는 ALB public 전환
2. [C-02] ALB Listener + Target Group 추가
3. [C-03] WAF Rule 2개 + Rate-based + 로깅 추가
4. [C-04] VPC Flow Log → S3 변경
5. [C-05] VGW 조건부 생성 수정
6. [C-06] RDS 패스워드 Secrets Manager 이관

### Phase 2 — 요구사항 충족 (High)
7. [H-01] EKS Node Group 사양 수정
8. [H-02] EKS Add-on 추가
9. [H-03] RDS Parameter Group 추가
10. [H-04] RDS Enhanced Monitoring + PI 활성화
11. [H-05] S3 보안 설정 (Public Block + 암호화 + 로깅)
12. [H-06] Route53 도메인명 + Health Check 경로 수정
13. [H-07] Route53 DNS Failover 구현
14. [H-08] CloudFront Price Class 수정

### Phase 3 — 운영 안정화 (Medium)
15. [M-01] outputs.tf 출력 추가
16. [M-02] backend.tf 주석 해제 + 계정 ID 입력
17. [M-03] terraform.tfvars 실제 Proxy VIP EIP 입력
18. [M-04] CloudFront Custom Error Response 추가
19. [M-05] ECR KMS 암호화
20. [M-06] ALB deletion_protection 활성화
21. [M-07] CloudTrail + AWS Config 모듈 추가

### Phase 4 — 코드 품질 (Low)
22~26. [L-01~L-05] 버전 제약, Default Tags, K8s 버전, S3 ARN output, onpre 수정 문서화

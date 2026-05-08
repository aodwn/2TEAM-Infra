# AWS Cloud Zone — Terraform 구현 계획 (v3)
## NTS Hometax Modernization · B2G Hybrid Cloud DR (CSAP)
## 온프레미스+클라우드 실제 환경 & 멀티리전 테스트 이중 적용 설계

---

## 0. 환경 구분 — 핵심 전제

이 Terraform 코드는 **단일 코드베이스**로 아래 두 환경을 모두 커버합니다.
변수(`terraform.tfvars`)만 바꿔서 환경 전환이 가능하도록 설계합니다.

| 항목 | 실제 환경 (Production) | 테스트 환경 (Multi-region PoC) |
|------|----------------------|-------------------------------|
| 온프레미스 위치 | 물리 데이터센터 | AWS 도쿄 (ap-northeast-1) |
| 온프레미스 CIDR | 실제 기업 네트워크 대역 | `10.0.0.0/16` + `10.10.0.0/16` |
| 클라우드 위치 | AWS 서울 (ap-northeast-2) | AWS 서울 (ap-northeast-2) |
| 클라우드 CIDR | 172.20.0.0/16 | 172.20.0.0/16 (동일) |
| 연결 방식 | AWS Direct Connect (전용선) | Site-to-Site VPN 또는 VPC Peering |
| CGW IP | 데이터센터 방화벽 공인 IP | 도쿄 Proxy VIP EIP |
| 온프레미스 DB | 물리 PostgreSQL 서버 | 도쿄 EC2 PostgreSQL |

> **전환 방법**: `terraform.tfvars`에서 `connectivity_mode`, `onprem_cidr`, `onprem_public_ip` 값만 변경

---

## 1. 연결 방식별 설계 (connectivity_mode 변수)

```
connectivity_mode = "direct_connect"   # 실제 환경 (기본값)
connectivity_mode = "vpn"              # 테스트: Site-to-Site VPN
connectivity_mode = "peering"          # 테스트: VPC Peering (가장 간단)
```

### 1-1. Direct Connect 모드 (실제 환경)

```
물리 데이터센터
    │  전용선 (AWS Direct Connect)
    ▼
[Direct Connect Location]
    │  Private Virtual Interface (VIF) ← 수동 생성 또는 별도 절차
    ▼
[Virtual Private Gateway] ── Seoul VPC (172.20.0.0/16)
    │  Route Propagation
    ▼
Private Subnets / DB Subnets
```

- Terraform: VGW 생성 + Route Propagation
- VIF 연결: AWS 콘솔 또는 별도 Terraform (파트너 작업 포함)

### 1-2. Site-to-Site VPN 모드 (테스트 권장)

```
도쿄 Proxy EC2 (strongSwan)              서울 VPC
[Customer Gateway] ─── IPSec Tunnel ──→ [Virtual Private Gateway]
10.0.1.x (Proxy VIP EIP)                172.20.0.0/16
```

- 도쿄 측: Proxy EC2에 strongSwan 설치 (소프트웨어 VPN GW 역할)
- 서울 측: CGW + VPN Connection + VGW (Terraform 자동 생성)
- Direct Connect와 동일한 라우팅 구조 → 실제 환경 전환 시 설정 변경 최소화
- **단점**: 도쿄 onpre terraform에 strongSwan 설정 추가 필요

### 1-3. VPC Peering 모드 (가장 빠른 테스트)

```
도쿄 VPC (10.0.0.0/16) ──── Peering ────  서울 VPC (172.20.0.0/16)
ap-northeast-1                             ap-northeast-2
```

- 암호화 없음 (실제 환경과 구조적 차이)
- 빠른 연결 검증 용도
- **단점**: DX/VPN과 라우팅 구조가 달라 실제 전환 시 재작업 필요

> **권장**: 테스트 시 `vpn` 모드 사용 → 실제 전환 시 `direct_connect`로 변경만 하면 됨

---

## 2. 온프레미스 Terraform 수정 필요 사항

클라우드 Terraform(`terraform/cloud`)과 연동하려면 **온프레미스 Terraform(`terraform/onpre`)에 아래 내용 추가가 필요합니다.**

| 연결 모드 | onpre 수정 내용 |
|-----------|---------------|
| **VPN** | Proxy EC2 userdata에 strongSwan 설치 추가<br>또는 도쿄 VPC에 VGW 추가 + VPN Connection accepter |
| **Peering** | Peering Connection accepter 추가<br>Route Table에 서울 CIDR(172.20.0.0/16) → Peering 경로 추가 |
| **Direct Connect** | onpre 측 수정 없음 (물리 장비 설정) |

> 이 계획서에서는 cloud terraform만 다루며, onpre 수정 사항은 별도 이슈로 관리합니다.

---

## 3. 최종 파일 구조 (36개 파일)

```
cloud/
├── PLAN.md                         ← 현재 문서
├── backend.tf                      ← S3 + DynamoDB remote state
├── main.tf                         ← Provider + 모듈 호출
├── variables.tf                    ← 전체 입력 변수
├── outputs.tf                      ← 출력값 (기존 파일 반영용)
├── terraform.tfvars                ← 실제 변수 값 (환경별 분기)
└── modules/
    ├── vpc/                        ← VPC, Subnet, NAT GW×3, Flow Logs
    │   ├── main.tf
    │   ├── variables.tf
    │   └── outputs.tf
    ├── s3/                         ← 3개 버킷 (backup, logs, static)
    │   ├── main.tf
    │   ├── variables.tf
    │   └── outputs.tf
    ├── ecr/                        ← ECR 레포 (frontend, backend)
    │   ├── main.tf
    │   ├── variables.tf
    │   └── outputs.tf
    ├── connectivity/               ← VGW + CGW + VPN/Peering/DX 분기
    │   ├── main.tf
    │   ├── variables.tf
    │   └── outputs.tf
    ├── waf/                        ← WAFv2 WebACL (us-east-1 provider)
    │   ├── main.tf
    │   ├── variables.tf
    │   └── outputs.tf
    ├── cloudfront/                 ← CloudFront Distribution
    │   ├── main.tf
    │   ├── variables.tf
    │   └── outputs.tf
    ├── alb/                        ← Internal ALB + SG
    │   ├── main.tf
    │   ├── variables.tf
    │   └── outputs.tf
    ├── eks/                        ← EKS Cluster + Node Group + Karpenter IAM
    │   ├── main.tf
    │   ├── variables.tf
    │   └── outputs.tf
    ├── rds/                        ← RDS PostgreSQL 15
    │   ├── main.tf
    │   ├── variables.tf
    │   └── outputs.tf
    └── route53/                    ← Private Zone + Failover Health Check
        ├── main.tf
        ├── variables.tf
        └── outputs.tf
```

---

## 4. 모듈 의존 관계 (빌드 순서)

```
s3  ──────────────────────────────────────────────┐
ecr                                               │
vpc ──→ connectivity                       waf (us-east-1)
    └──→ alb ──→ eks ──→ rds                     │
                           │              cloudfront ◄──────┘
                      route53                 │
                           │                  │(alb dns)
                           └──────────────────┘
```

| 순서 | 모듈 | 의존 모듈 |
|------|------|----------|
| 1 | s3 | 없음 |
| 2 | ecr | 없음 |
| 3 | vpc | 없음 |
| 4 | waf | s3 |
| 5 | connectivity | vpc |
| 6 | alb | vpc, s3 |
| 7 | eks | vpc, alb, ecr |
| 8 | rds | vpc, eks |
| 9 | cloudfront | alb, waf, s3 |
| 10 | route53 | vpc, cloudfront, alb |

---

## 5. 핵심 아키텍처 결정 사항

### 5-1. Variable-Driven 환경 전환

```hcl
# terraform.tfvars — 테스트 환경
connectivity_mode     = "vpn"
onprem_cidr           = "10.0.0.0/16"     # 도쿄 VPC Primary CIDR
onprem_cidr_secondary = "10.10.0.0/16"   # 도쿄 VPC Secondary CIDR
onprem_public_ip      = "52.192.x.x"     # 도쿄 Proxy VIP EIP (CGW)

# terraform.tfvars — 실제 환경
connectivity_mode     = "direct_connect"
onprem_cidr           = "192.168.0.0/16" # 실제 데이터센터 CIDR
onprem_cidr_secondary = ""               # 없으면 빈 문자열
onprem_public_ip      = "XXX.XXX.XXX.XXX" # 데이터센터 방화벽 공인 IP
```

### 5-2. connectivity 모듈 내부 로직

```hcl
# VGW: 항상 생성 (DX와 VPN 공통)
resource "aws_vpn_gateway" "vgw" { ... }

# CGW + VPN Connection: vpn 모드일 때만
resource "aws_customer_gateway" "cgw" {
  count      = var.connectivity_mode == "vpn" ? 1 : 0
  ip_address = var.onprem_public_ip
  bgp_asn    = 65000
}

resource "aws_vpn_connection" "main" {
  count               = var.connectivity_mode == "vpn" ? 1 : 0
  vpn_gateway_id      = aws_vpn_gateway.vgw.id
  customer_gateway_id = aws_customer_gateway.cgw[0].id
  type                = "ipsec.1"
  static_routes_only  = true
}

# VPC Peering: peering 모드일 때만
resource "aws_vpc_peering_connection" "to_onprem" {
  count       = var.connectivity_mode == "peering" ? 1 : 0
  vpc_id      = var.seoul_vpc_id
  peer_vpc_id = var.onprem_vpc_id          # 도쿄 VPC ID (input)
  peer_region = "ap-northeast-1"
  auto_accept = false                       # 도쿄 측 수락 필요
}
```

### 5-3. RDS 식별자 — failover.sh 정합

`k8s/scripts/failover.sh` 하드코딩 값:
```bash
aws rds promote-read-replica --db-instance-identifier seoul-dr-replica
```
→ Terraform: `identifier = "seoul-dr-replica"` 고정

### 5-4. DB 설정 — ansible/group_vars/all.yml 정합

| 항목 | 값 | 출처 |
|------|-----|------|
| DB 이름 | `hometax_db` | `all.yml: db_name` |
| DB 유저 | `hometax` | `all.yml: db_user` |
| DB 포트 | `5432` | `all.yml: db_primary_port` |

### 5-5. S3 백업 버킷명 — ansible 정합

`all.yml: s3_bucket: "nts-db-backup-2team"`
→ Terraform S3 backup 버킷: `nts-db-backup-2team-{account_id}`
→ 후처리 스크립트로 `all.yml` 자동 업데이트

### 5-6. ECR — values-dr.yaml Harbor 대체

`k8s/charts/hometax/values-dr.yaml` 수정 대상:
```yaml
# Before (Harbor IP 하드코딩)
repository: "10.0.40.111/nts-dr/frontend"

# After (ECR)
repository: "{account_id}.dkr.ecr.ap-northeast-2.amazonaws.com/nts-dr/frontend"
```
→ Terraform ECR output → 후처리 스크립트 자동 반영

### 5-7. WAF Provider 분리 (us-east-1 필수)

CloudFront 연결 WAFv2는 us-east-1에만 생성 가능.
```hcl
provider "aws" { alias = "us_east_1"; region = "us-east-1" }
module "waf" { providers = { aws = aws.us_east_1 } }
```

### 5-8. ALB — CloudFront 전용 접근

SG Ingress: `data "aws_ec2_managed_prefix_list"` 로 CloudFront Managed Prefix List만 허용.
직접 ALB 접근 차단 (CloudFront 우회 방지).

### 5-9. EKS Private Endpoint

API 서버 공개 엔드포인트 비활성화.
`kubectl` 접근: 온프레미스 Bastion 또는 VPN/DX 터널 경유.

### 5-10. DB 동기화 방식 — Ansible 백업+복원 (DMS 미사용)

실시간 CDC 대신 기존 Ansible 플레이북으로 처리합니다.

```
[온프레미스 PostgreSQL]  10.0.20.10:5432
          │  WAL archive + pg_dump (10분 간격)
          │  ansible/3_setup-backup.yml
          ▼
[S3 백업 버킷]  nts-db-backup-2team-{account}
          │  DR 전환 시 1회 실행
          │  ansible/6_restore-to-rds.yml
          ▼
[RDS PostgreSQL]  172.20.20.x
  identifier: seoul-dr-replica
```

- **RPO**: 약 10분 (pg_dump 주기 기준)
- **별도 인프라 불필요**: 기존 Ansible으로 완결

---

## 6. 네트워크 설계

### 서울 클라우드 VPC (172.20.0.0/16)

| 구분 | CIDR | AZ | 용도 |
|------|------|----|------|
| VPC | 172.20.0.0/16 | — | 온프레미스 10.0.0.0/16 비중첩 ✅ |
| Public-A | 172.20.0.0/24 | 2a | NAT GW, IGW |
| Public-B | 172.20.1.0/24 | 2b | NAT GW |
| Public-C | 172.20.2.0/24 | 2c | NAT GW |
| Private-A | 172.20.10.0/24 | 2a | ALB, EKS Worker |
| Private-B | 172.20.11.0/24 | 2b | EKS Worker |
| Private-C | 172.20.12.0/24 | 2c | EKS Worker |
| DB-A | 172.20.20.0/24 | 2a | RDS Primary |
| DB-B | 172.20.21.0/24 | 2b | RDS Standby |
| DB-C | 172.20.22.0/24 | 2c | RDS 예비 |

### 라우팅 추가 (connectivity 모듈)

| 라우트 테이블 | 목적지 | 게이트웨이 |
|------------|--------|-----------|
| Private RT | 온프레미스 CIDR | VGW (Route Propagation) |
| DB RT | 온프레미스 CIDR | VGW (Route Propagation) |

---

## 7. Security Group 설계 (온프레미스 연동 포함)

| SG | 추가 규칙 | 이유 |
|----|----------|------|
| RDS SG | 5432 ← 온프레미스 CIDR | Ansible restore-to-rds (DR 전환 시) |
| EKS Worker SG | 443 ← 온프레미스 CIDR | kubectl (온프레미스 Bastion 경유) |
| ALB SG | CloudFront Prefix List만 허용 | CloudFront 우회 방지 |

---

## 8. S3 버킷 설계

| 버킷 | 용도 | 버전관리 | 라이프사이클 | 정합 파일 |
|------|------|----------|-------------|---------|
| `nts-db-backup-2team-{account}` | DB 백업 | ON | 90일 → Glacier | `ansible/group_vars/all.yml` |
| `hometax-logs-prod-{account}` | ALB/CF/WAF/VPC 로그 | ON | 365일 후 삭제 | — |
| `hometax-static-prod-{account}` | CF 정적 자산 | ON | — | — |

---

## 9. RDS 설계

| 항목 | 값 | 정합 파일 |
|------|-----|---------|
| Identifier | `seoul-dr-replica` | `k8s/scripts/failover.sh` |
| DB Name | `hometax_db` | `ansible/group_vars/all.yml` |
| Username | `hometax` | `ansible/group_vars/all.yml` |
| Engine | PostgreSQL 15.x | 요구사항 |
| Class | db.r6g.xlarge | 요구사항 |
| Multi-AZ | true | 요구사항 |
| Storage | 500GB gp3, KMS | 요구사항 |
| Deletion Protection | true | 요구사항 |
| Backup Retention | 7일 | 요구사항 |

---

## 10. Terraform Output → 기존 파일 반영 (배포 후처리)

```powershell
# terraform apply 완료 후 실행

$RDS    = terraform output -raw rds_endpoint
$ECR_FE = terraform output -raw ecr_frontend_url
$ECR_BE = terraform output -raw ecr_backend_url

# ansible/group_vars/all.yml
(Get-Content ../../ansible/group_vars/all.yml) `
  -replace 'rds_endpoint:.*', "rds_endpoint: `"$RDS`"" |
  Set-Content ../../ansible/group_vars/all.yml

# k8s/prod/configmap-failover.yaml
(Get-Content ../../k8s/prod/configmap-failover.yaml) `
  -replace 'DB_HOST:.*', "  DB_HOST: `"$RDS`"" |
  Set-Content ../../k8s/prod/configmap-failover.yaml

# k8s/charts/hometax/values-dr.yaml
(Get-Content ../../k8s/charts/hometax/values-dr.yaml) `
  -replace '10\.0\.40\.111/nts-dr/frontend', $ECR_FE `
  -replace '10\.0\.40\.111/nts-dr/backend',  $ECR_BE |
  Set-Content ../../k8s/charts/hometax/values-dr.yaml
```

---

## 11. EKS 배포 후 수동 작업 (기존 k8s/ 파일 활용)

```bash
# 1. kubeconfig 업데이트 (seoul-cluster context — failover.sh와 이름 일치)
aws eks update-kubeconfig \
  --name hometax-eks-prod \
  --region ap-northeast-2 \
  --alias seoul-cluster

# 2. 기존 k8s 리소스 적용 (파일 이미 완성)
kubectl apply -f k8s/cluster/namespaces.yaml
kubectl apply -f k8s/cluster/storageclass-ebs-gp3.yaml
kubectl apply -f k8s/rbac/rbac.yaml

# 3. ArgoCD 설치 + 기존 application.yaml 적용
helm install argocd argo/argo-cd -n argocd --create-namespace \
  -f k8s/argocd/values.yaml
kubectl apply -f k8s/argocd/application.yaml   # 이미 완성

# 4. Monitoring 스택
helm install kube-prometheus-stack prometheus-community/kube-prometheus-stack \
  -f k8s/monitoring/values.yaml -n monitoring

# 5. Karpenter NodePool CRD (Terraform IRSA 이후)
kubectl apply -f k8s/cluster/karpenter-nodepool.yaml
```

---

## 12. 사전 준비 사항

```powershell
# 1. AWS 자격증명 확인
aws sts get-caller-identity

# 2. Terraform State S3 버킷 생성 (최초 1회)
$ACCOUNT = aws sts get-caller-identity --query Account --output text
aws s3 mb s3://hometax-terraform-state-$ACCOUNT --region ap-northeast-2
aws s3api put-bucket-versioning `
  --bucket hometax-terraform-state-$ACCOUNT `
  --versioning-configuration Status=Enabled

# 3. DynamoDB Lock 테이블 생성
aws dynamodb create-table `
  --table-name hometax-terraform-lock `
  --attribute-definitions AttributeName=LockID,AttributeType=S `
  --key-schema AttributeName=LockID,KeyType=HASH `
  --billing-mode PAY_PER_REQUEST `
  --region ap-northeast-2
```

---

## 13. 배포 순서

```bash
cd 2TEAM-Infra/terraform/cloud

terraform init
terraform validate
terraform plan -out=tfplan
terraform apply tfplan
```

**예상 리소스 수**: 약 100~120개
**예상 소요 시간**: 약 25~40분 (EKS 15분, RDS 10분)

---

## 14. 파일 생성 목록 (총 36개)

| # | 파일 | 설명 |
|---|------|------|
| 1 | `backend.tf` | Remote state |
| 2 | `main.tf` | Provider + 모듈 호출 |
| 3 | `variables.tf` | 입력 변수 (connectivity_mode 포함) |
| 4 | `outputs.tf` | 출력값 |
| 5 | `terraform.tfvars` | 변수 값 |
| 6~8 | `modules/vpc/*` | VPC/Subnet/NAT×3/FlowLog |
| 9~11 | `modules/s3/*` | S3 버킷 3개 |
| 12~14 | `modules/ecr/*` | ECR 레포 2개 |
| 15~17 | `modules/connectivity/*` | VGW + CGW + VPN/Peering/DX 분기 |
| 18~20 | `modules/waf/*` | WAFv2 (us-east-1) |
| 21~23 | `modules/cloudfront/*` | CloudFront |
| 24~26 | `modules/alb/*` | Internal ALB |
| 27~29 | `modules/eks/*` | EKS + Karpenter IAM |
| 30~32 | `modules/rds/*` | RDS PostgreSQL 15 |
| 33~35 | `modules/route53/*` | Route53 Failover |
| 36 | `PLAN.md` | 현재 문서 |

---

---

## [가정 사항] 연결 방식별 전제 조건

### A. Direct Connect (실제 환경 — 기본 가정)

> **가정**: 온프레미스 데이터센터와 AWS 서울 리전 간 AWS Direct Connect 전용선이 개통되어 있음.

| 항목 | 가정 값 |
|------|--------|
| 연결 대역폭 | 1Gbps 이상 |
| BGP ASN (온프레미스) | 65000 (협의 필요) |
| VIF 유형 | Private VIF |
| VIF 생성 | AWS 콘솔 또는 파트너 포털에서 수동 생성 (Terraform 범위 외) |
| 라우팅 | BGP 동적 라우팅 또는 정적 라우팅 |

**Terraform이 생성하는 리소스**: VGW (Virtual Private Gateway), Route Propagation
**Terraform 범위 외**: DX Connection, DX Location, Private VIF (파트너/콘솔 작업)

---

### B. Site-to-Site VPN (테스트 환경 — 검토 중)

> **가정**: 실제 Direct Connect 대신 IPSec Site-to-Site VPN으로 도쿄-서울 간 암호화 터널을 구성.
> Direct Connect와 동일한 VGW 기반 라우팅 구조를 유지하므로 실제 전환 시 최소 변경.

| 항목 | 가정 값 |
|------|--------|
| 도쿄 측 VPN 게이트웨이 | 도쿄 Proxy EC2에 strongSwan 설치 (소프트웨어 GW) |
| CGW IP | 도쿄 Proxy VIP EIP (`terraform output proxy_vip_public_ip`) |
| BGP ASN | 65000 (도쿄 측) |
| 라우팅 | Static Routes (테스트), BGP 선택 가능 |
| 터널 수 | 2개 (AWS VPN 기본: 이중화) |

**추가 작업 (onpre terraform)**:
- 도쿄 Proxy EC2 userdata에 strongSwan 설치 및 VPN 설정 추가
- 도쿄 VPC Route Table에 서울 CIDR(`172.20.0.0/16`) → strongSwan ENI 경로 추가
- 도쿄 Proxy SG에 UDP 500, UDP 4500 (IKE/IPSec) Ingress 추가

**Terraform 변수 설정**:
```hcl
connectivity_mode = "vpn"
onprem_public_ip  = "<도쿄 Proxy VIP EIP>"   # terraform output -raw proxy_vip_public_ip (onpre)
onprem_cidr       = "10.0.0.0/16"
```

---

### C. VPC Peering (가장 빠른 테스트 — 보조 옵션)

> **가정**: IPSec 설정 없이 AWS VPC Peering으로 도쿄-서울 간 직접 연결.
> 암호화 없음 / 실제 환경과 구조 차이 있음 → 기능 검증 목적으로만 사용.

| 항목 | 가정 값 |
|------|--------|
| Requester | 서울 VPC (cloud terraform에서 생성) |
| Accepter | 도쿄 VPC (onpre terraform에서 수락 필요) |
| 도쿄 VPC ID | `terraform output vpc_id` (onpre) 값을 변수로 입력 |
| 암호화 | 없음 (AWS 백본 네트워크 내부 전송) |

**Terraform 변수 설정**:
```hcl
connectivity_mode = "peering"
onprem_vpc_id     = "<도쿄 VPC ID>"   # terraform output -raw vpc_id (onpre)
onprem_cidr       = "10.0.0.0/16"
```

**주의**: Peering 수락은 도쿄 AWS 계정(또는 동일 계정)에서 별도 수락 필요.
동일 계정이면 `auto_accept = true` 설정 가능.

---

## 15. 예상 비용 (서울 ap-northeast-2 기준)

> **기준**: EKS 노드 2개, RDS Multi-AZ, NAT Gateway 3개 (AZ별 1개)
> **환율**: 1 USD ≈ 1,400 KRW 기준

### 월간 비용 상세

| 서비스 | 사양 | 월 비용 (USD) |
|---|---|---|
| EKS 클러스터 | 관리형 컨트롤 플레인 | $72 |
| EKS 노드 | t3.xlarge × 2 (On-Demand) | $264 |
| EKS EBS | gp3 100GB × 2 | $18 |
| NAT Gateway | × 1 (단일화) | $42 |
| RDS PostgreSQL | db.t3.medium Multi-AZ | $67 |
| RDS 스토리지 | 500GB gp2 | $69 |
| RDS KMS | 키 관리 | $1 |
| RDS Secrets Manager | 비밀번호 자동 관리 | $0.40 |
| ALB | Internal ALB | $16 |
| CloudFront | VPC Origin | $11 |
| WAF | WebACL + 4규칙 | $9 |
| Route53 | Private Hosted Zone + Health Check | $1 |
| S3 | 버킷 3개 (db/storage/logs) | $2 |
| CloudTrail | 관리 이벤트 (무료 티어) | $0 |
| AWS Config | 레코더 + 규칙 3개 | $7 |
| ECR | 이미지 스토리지 | $1 |
| **합계** | | **≈ $589/월** |

### 단기 테스트 비용 (5일)

| 구분 | 비용 |
|---|---|
| 5일 예상 비용 | **≈ $98** |
| 원화 환산 | **≈ 137,000원** |

### 비용 절감 옵션 (테스트 환경)

| 항목 | 절감 방법 | 절감액 |
|---|---|---|
| NAT Gateway | 3개 → 1개 단일화 | -$85/월 ✅ 적용됨 |
| RDS | Multi-AZ 비활성화 | -$228/월 |
| RDS 인스턴스 | r6g.xlarge → t3.medium | -$390/월 ✅ 적용됨 |
| EKS 노드 | On-Demand → Spot Instance | -$160/월 |

> **테스트 환경 최소 구성 시**: ≈ $256/월 (≈ $43/5일)

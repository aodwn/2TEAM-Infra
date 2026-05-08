# NTS Hometax — Hybrid Cloud Infrastructure

국세청 홈택스 서비스의 재해복구(DR) 및 고가용성(HA)을 위한 하이브리드 클라우드 인프라 레포지토리입니다.

온프레미스(도쿄 리전) ↔ AWS 서울 리전 간 CDC 기반 실시간 동기화 및 Burst/DR 자동화를 구현합니다.

---

## 아키텍처 개요

```
온프레미스 (도쿄 리전)                     AWS 서울 리전
──────────────────────                   ──────────────────────
HAProxy (Active-Active)                  CloudFront → WAF → ALB
App Server (Spring Boot / JS)    ←CDC→   EKS (Burst/DR)
DB Primary (PostgreSQL)          ←CDC→   RDS PostgreSQL
DB Replica                               S3 (WAL 아카이빙)
Harbor (이미지 레지스트리)       →Push→  ECR

             Direct Connect / VPC Peering
```

**시나리오 1 (Burst)**: 온프레 과부하 → 서울 EKS로 트래픽 분산 (Route53 70/30)  
**시나리오 2 (DR)**: 온프레 전체 마비 → Route53 헬스체크 자동 전환 → 서울 EKS + RDS

---

## 디렉토리 구조

```
.
├── terraform/
│   ├── onpre/              # 온프레미스 AWS 리소스 (도쿄 리전)
│   │   ├── instances.tf    # EC2 인스턴스 (App, DB, Automation 등)
│   │   ├── iam.tf          # IAM Role / 정책
│   │   ├── security_groups.tf
│   │   └── ...
│   └── cloud/              # 서울 리전 클라우드 리소스
│       ├── 1-network/      # VPC, 서브넷, ECR, S3, Peering
│       ├── 2-security/     # WAF, 보안 그룹
│       ├── 3-compute/      # EKS, RDS, ALB, DMS, CloudFront
│       └── modules/        # 재사용 모듈 (rds, eks, ecr, alb 등)
│
├── ansible/
│   ├── group_vars/
│   │   └── all.yml         # 전체 변수 (scripts/setup-vars.sh로 자동 채움)
│   ├── inventory/
│   │   └── hosts.ini       # 서버 인벤토리
│   ├── 0_install-k8s.yml
│   ├── 1_install-postgresql.yml
│   ├── 2_setup-replication.yml
│   ├── 8_install-harbor.yml
│   ├── 15_setup-eks-karpenter.yml  # 클라우드 전용 (EKS Karpenter + app-secret)
│   ├── 16_setup-burst-cron.yml     # 클라우드 전용 (automation-01 크론 등록)
│   └── site.yml            # 전체 실행 (온프레미스)
│
├── k8s/
│   ├── charts/hometax/     # Helm 차트
│   │   ├── values.yaml     # 온프레 기본값
│   │   └── values-dr.yaml  # DR 환경 override (ECR 이미지 + RDS)
│   ├── karpenter/          # Karpenter NodePool / EC2NodeClass
│   └── scripts/
│       ├── burst.sh        # S1: 서울 EKS 배포 + Route53 70/30
│       └── failback.sh     # S2: 온프레 복구 후 DMS 재시작
│
├── scripts/
│   └── setup-vars.sh       # terraform output → all.yml 자동 업데이트
│
└── monitoring/             # Prometheus, Grafana, Loki 설정
```

---

## 초기 설정 순서

### 1. Terraform apply

`3-compute`가 온프레 remote state를 참조하므로 아래 순서를 지켜야 합니다.

```bash
# Step 1 — 온프레(도쿄) + 1-network 동시 apply (서로 독립)
terraform -chdir=terraform/onpre apply
terraform -chdir=terraform/cloud/1-network apply

# Step 2 — 2-security (1-network 완료 후)
terraform -chdir=terraform/cloud/2-security apply

# Step 3 — 3-compute (onpre + 1-network + 2-security 완료 후)
terraform -chdir=terraform/cloud/3-compute apply
```

### 2. all.yml 자동 업데이트

3-compute apply 완료 후 1회 실행합니다. (1-network, 3-compute output 참조)

```bash
bash scripts/setup-vars.sh
```

자동으로 채워지는 항목:

| 항목 | 출처 |
|---|---|
| `rds_endpoint` | 3-compute terraform output |
| `rds_password` | AWS Secrets Manager (RDS 자동 관리) |
| `ecr_frontend_url` / `ecr_backend_url` | 1-network terraform output |
| `harbor_ecr_access_key` / `harbor_ecr_secret_key` | 1-network terraform output |

### 3. Ansible 실행

```bash
cd ansible

# 온프레미스 전체 실행
ansible-playbook -i inventory/hosts.ini site.yml

# 온프레미스 개별 실행
ansible-playbook -i inventory/hosts.ini 1_install-postgresql.yml
ansible-playbook -i inventory/hosts.ini 8_install-harbor.yml
```

#### 클라우드(EKS) 전용 — site.yml과 별도 실행

```bash
# EKS Karpenter 설치 + app-secret 초기 생성 (3-compute apply 완료 후)
ansible-playbook -i inventory/hosts.ini 15_setup-eks-karpenter.yml

# automation-01 크론 등록 (burst.sh 5분 간격 자동 실행)
ansible-playbook -i inventory/hosts.ini 16_setup-burst-cron.yml
```

### 4. Helm 초기 배포 (서울 EKS)

```bash
# kubeconfig 등록
aws eks update-kubeconfig --name hometax-eks-prod --region ap-northeast-2 --alias cloud-cluster

# 배포
helm upgrade --install hometax k8s/charts/hometax \
  -f k8s/charts/hometax/values.yaml \
  -f k8s/charts/hometax/image-tags.yaml \
  -f k8s/charts/hometax/values-dr.yaml \
  -n prod --create-namespace
```

---

## 시나리오 실행

### S1. Burst — 온프레 과부하 → 서울 EKS 트래픽 분산

| 항목 | 내용 |
|---|---|
| **트리거** | 온프레 HPA `currentReplicas == maxReplicas` 감지 |
| **자동화** | automation-01 크론 (5분 간격) → `burst.sh --force` 자동 실행 |
| **전환** | Route53 가중치 onprem: 100 → 70 / cloud: 0 → 30 |
| **노드** | Karpenter가 EKS 워커 노드 자동 프로비저닝 |

```bash
# 수동 실행 (automation-01 또는 로컬)
./k8s/scripts/burst.sh           # HPA 상태 확인 후 프롬프트
./k8s/scripts/burst.sh --force   # 강제 실행 (크론/자동화용)

# 롤백 (Route53 원복 + EKS 배포 제거)
./k8s/scripts/burst.sh --rollback
```

---

### S2. DR — 온프레 전체 마비 → 서울 자동 전환

| 항목 | 내용 |
|---|---|
| **트리거** | Route53 헬스체크 실패 감지 (약 90초) |
| **전환** | DNS 자동 전환 → 서울 ALB → EKS → RDS |
| **스크립트** | 별도 실행 불필요 (Route53이 자동 처리) |

> 서울 EKS 파드는 이미 RDS 엔드포인트를 바라보고 있어 DNS 전환만으로 즉시 서비스 가능합니다.

---

### S2. Failback — 온프레 복구 후 원복

| 항목 | 내용 |
|---|---|
| **Case A** | DB 정상 → CDC lag 확인 후 역방향 DMS 중단 → ConfigMap 원복 → 파드 재시작 |
| **Case B** | DB 손상 → `pg_basebackup` RDS→온프레 전체 복구 → Primary 승격 → DMS 재시작 |

```bash
./k8s/scripts/failback.sh
```

---

## 브랜치 전략

| 브랜치 | 용도 |
|---|---|
| `main` | 데모 최종본 |
| `develop` | 통합 브랜치 |
| `feat/기능명` | 개인 작업 브랜치 |

**작업 흐름**: `feat/` → PR → `develop` → PR → `main`

---

## 커밋 컨벤션

| 타입 | 의미 |
|---|---|
| `feat` | 새 기능 / 리소스 추가 |
| `fix` | 버그 수정 |
| `refactor` | 리팩토링 |
| `docs` | 문서 수정 |
| `remove` | 파일 / 리소스 제거 |

---

## 주요 변수 (all.yml)

| 변수 | 설명 | 설정 방법 |
|---|---|---|
| `rds_endpoint` | RDS 엔드포인트 | setup-vars.sh 자동 |
| `rds_password` | RDS 패스워드 | setup-vars.sh 자동 |
| `dms_task_arn` | 정방향 DMS ARN (온프레→RDS) | 수동 |
| `dms_task_arn_reverse` | 역방향 DMS ARN (RDS→온프레) | 수동 |
| `harbor_ecr_access_key` | Harbor→ECR 복제 IAM 키 | setup-vars.sh 자동 |
| `ecr_frontend_url` | ECR 프론트엔드 이미지 URL | setup-vars.sh 자동 |
| `eks_cluster_name` | EKS 클러스터 이름 | `hometax-eks-prod` |
| `karpenter_version` | Karpenter Helm 버전 | `1.1.0` |

---

## 참고

- Tokyo NAT GW IP는 `terraform/onpre` remote state에서 자동 참조 (`nat_eip_public_ip`)
- RDS 패스워드는 AWS Secrets Manager 자동 로테이션 적용 (`manage_master_user_password = true`)
- Harbor → ECR 복제 정책: `nts-dr/**` 이미지 push 시 이벤트 기반 자동 복제

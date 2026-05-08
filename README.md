# NTS Hometax — Hybrid Cloud Infrastructure

국세청 홈택스 서비스의 재해복구(DR) 및 고가용성(HA)을 위한 하이브리드 클라우드 인프라 레포지토리입니다.

온프레미스(도쿄 리전) ↔ AWS 서울 리전 간 CDC 기반 실시간 동기화 및 Burst/DR 자동화를 구현합니다.

---

## 아키텍처 개요

```
온프레미스 (도쿄 리전 ap-northeast-1)        AWS 서울 리전 (ap-northeast-2)
─────────────────────────────────────       ──────────────────────────────────
HAProxy (Active-Active, Let's Encrypt)      CloudFront → WAF → ALB
App Server (Spring Boot / React)   ←CDC→   EKS + Karpenter (Burst/DR)
DB Primary (PostgreSQL 14)         ←DMS→   RDS PostgreSQL (서울 Replica)
DB Standby (Streaming Replication)          S3 (WAL 아카이빙)
Harbor (이미지 레지스트리)         →Rep→   ECR (자동 복제)
NFS (정적 파일 / 업로드)
Prometheus + Grafana + Loki (모니터링)

              VPC Peering (도쿄 ↔ 서울)
```

**시나리오 1 (Burst)**: 온프레 HPA 포화 → 서울 EKS로 트래픽 분산 (Route53 60/40)
**시나리오 2 (DR)**: 온프레 전체 마비 → Route53 헬스체크 자동 전환 → 서울 EKS + RDS

---

## 기술 스택

| 영역 | 기술 |
|---|---|
| IaC | Terraform (modular, remote state) |
| 구성 관리 | Ansible (16개 플레이북) |
| 컨테이너 오케스트레이션 | Kubernetes (Kubespray), EKS |
| 노드 자동 프로비저닝 | Karpenter v1.1.0 |
| GitOps | ArgoCD |
| 앱 패키징 | Helm Chart |
| 이미지 레지스트리 | Harbor → ECR 복제 |
| DB | PostgreSQL 14 (Primary/Standby), AWS RDS |
| CDC | AWS DMS (정방향/역방향) |
| 모니터링 | Prometheus + Grafana + Loki + Alertmanager + Blackbox Exporter |
| 로그 수집 | Promtail → Loki |
| L7 로드밸런서 | HAProxy (Let's Encrypt DNS-01 TLS) |
| DNS/트래픽 제어 | AWS Route53 (가중치 기반 + 헬스체크) |
| CI/CD | GitHub Actions + Self-hosted Runner |

---

## 디렉토리 구조

```
.
├── terraform/
│   ├── onpre/                    # 온프레미스 AWS 리소스 (도쿄 리전)
│   │   ├── vpc.tf                # VPC, 서브넷, 라우팅
│   │   ├── instances.tf          # EC2 (App, DB, Bastion, Automation, Storage, Proxy)
│   │   ├── iam.tf / iam_proxy.tf # IAM Role / 정책 (S3, Route53, DMS 등)
│   │   ├── security_groups.tf    # 보안 그룹
│   │   └── subnets.tf
│   └── cloud/                    # 서울 리전 클라우드 리소스
│       ├── 1-network/            # VPC, 서브넷, ECR, S3, VPC Peering
│       ├── 2-security/           # WAF, 보안 그룹
│       ├── 3-compute/            # EKS, RDS, ALB, DMS, CloudFront, CloudTrail
│       └── modules/              # 재사용 모듈
│           ├── alb/              # Application Load Balancer
│           ├── cloudfront/       # CloudFront 배포
│           ├── cloudtrail/       # 감사 로그
│           ├── connectivity/     # VPC Peering / 연결
│           ├── dms/              # Database Migration Service
│           ├── ecr/              # Elastic Container Registry
│           ├── eks/              # EKS 클러스터 + ALB Controller
│           ├── rds/              # RDS PostgreSQL
│           ├── route53/          # DNS + 헬스체크
│           ├── s3/               # WAL 아카이빙 / 덤프 버킷
│           ├── vpc/              # VPC
│           └── waf/              # Web Application Firewall
│
├── ansible/
│   ├── group_vars/
│   │   ├── all.yml               # 전체 공통 변수 (setup-vars.sh로 자동 채움)
│   │   ├── app.yml               # 앱 서버 변수
│   │   ├── automation.yml        # Automation 서버 변수
│   │   ├── control_plane.yml     # K8s 컨트롤 플레인 변수
│   │   ├── harbor_nfs.yml        # Harbor / NFS 서버 변수
│   │   └── workers.yml           # K8s 워커 노드 변수
│   ├── inventory/hosts.ini       # 서버 인벤토리
│   ├── templates/                # Jinja2 템플릿
│   │   ├── haproxy.cfg.j2        # HAProxy 설정
│   │   ├── harbor.yml.j2         # Harbor 설정
│   │   ├── pg_hba.conf.j2        # PostgreSQL 접근 제어
│   │   ├── backup.sh.j2          # DB 백업 스크립트
│   │   ├── promtail-config.yml.j2 # Promtail 로그 수집 설정
│   │   └── ...
│   ├── 0_install-k8s.yml         # Kubespray K8s 클러스터 구성
│   ├── 1_install-postgresql.yml  # PostgreSQL 14 설치
│   ├── 2_setup-replication.yml   # Streaming Replication 설정
│   ├── 3_setup-backup.yml        # S3 WAL 아카이빙 + pg_dump 크론
│   ├── 7_install-nfs.yml         # NFS 서버 설치
│   ├── 8_install-harbor.yml      # Harbor 레지스트리 설치
│   ├── 9_install-runner.yml      # GitHub Self-hosted Runner 설치
│   ├── 10_configure-docker-registry.yml  # Docker insecure-registry 설정
│   ├── 11_setup-k8s-resources.yml        # K8s 초기 리소스 + 앱 배포
│   ├── 12_install-monitoring-agents.yml  # Node Exporter + Promtail (VM)
│   ├── 13_install-haproxy.yml            # HAProxy + Let's Encrypt TLS
│   ├── 14_deploy-monitoring-stack.yml    # Prometheus/Grafana/Loki 배포
│   ├── 14_failback-db.yml                # DB 손상 시 RDS→온프레 복구
│   ├── 15_setup-eks-karpenter.yml        # EKS Karpenter 설치 (클라우드 전용)
│   ├── 16_setup-burst-cron.yml           # Burst 자동화 크론 등록 (클라우드 전용)
│   └── site.yml                          # 온프레미스 전체 실행 순서
│
├── k8s/
│   ├── argocd/                   # ArgoCD GitOps 설정
│   │   ├── application.yaml      # 앱 배포 Application
│   │   ├── argocd-ingress.yaml   # ArgoCD Ingress
│   │   ├── ingress-apps.yaml     # ingress-nginx App
│   │   └── monitoring-apps.yaml  # 모니터링 스택 App
│   ├── charts/hometax/           # Helm 차트 (frontend + backend)
│   │   ├── templates/            # ConfigMap, Deployment, HPA, Ingress, NetworkPolicy, Service
│   │   ├── values.yaml           # 온프레미스 기본값
│   │   ├── values-dr.yaml        # DR 환경 override (ECR 이미지 + RDS)
│   │   └── image-tags.yaml       # CI/CD에서 자동 갱신되는 이미지 태그
│   ├── cluster/
│   │   ├── namespaces.yaml       # prod / monitoring / cicd Namespace
│   │   ├── storageclass-ebs-gp3.yaml  # EBS gp3 StorageClass (서울 DR)
│   │   └── kubespray-hosts.yaml  # Kubespray 클러스터 구성
│   ├── ingress-nginx/            # ingress-nginx Helm values
│   ├── karpenter/
│   │   ├── ec2nodeclass.yaml     # EC2NodeClass (AMI, 서브넷, SG)
│   │   └── nodepool.yaml         # NodePool (인스턴스 타입, 스케일링 정책)
│   ├── monitoring/
│   │   ├── values.yaml           # kube-prometheus-stack (Prometheus/Grafana/Alertmanager)
│   │   ├── loki-values.yaml      # Loki 스택
│   │   ├── blackbox-values.yaml  # Blackbox Exporter (HAProxy 엔드포인트 프로빙)
│   │   ├── custom/               # 커스텀 리소스
│   │   │   ├── backend-servicemonitor.yaml      # Backend ServiceMonitor
│   │   │   ├── grafana-ingress.yaml             # Grafana Ingress
│   │   │   ├── postgres-dashboard-configmap.yaml
│   │   │   └── traffic-overload-rules.yaml      # Burst 트리거 알람 룰
│   │   └── dashboards/
│   │       └── postgres-overview.json           # PostgreSQL 커스텀 대시보드
│   ├── prod/                     # 온프레미스 K8s 매니페스트
│   │   ├── configmap-onprem.yaml # 평상시 ConfigMap (도쿄 DB)
│   │   ├── deployments.yaml      # frontend + backend Deployment
│   │   ├── services.yaml         # ClusterIP + postgres ExternalName
│   │   ├── ingress.yaml          # nginx-ingress
│   │   ├── hpa-pdb.yaml          # HPA (CPU 70%) + PDB
│   │   └── networkpolicy.yaml    # NetworkPolicy
│   ├── rbac/rbac.yaml            # RBAC 설정
│   ├── vault/values.yaml.j2      # Vault (비활성, 향후 시크릿 관리용)
│   └── scripts/
│       ├── burst.sh              # S1: 서울 EKS 배포 + Route53 60/40 전환
│       ├── failback.sh           # 온프레 복구 후 DMS 원복
│       ├── full-deploy.sh        # 전체 배포 자동화
│       ├── push-images-to-harbor.sh  # Harbor 이미지 푸시
│       └── setup-nginx-ingress.sh    # ingress-nginx 초기 설치
│
├── scripts/
│   └── setup-vars.sh             # terraform output → all.yml 자동 업데이트
│
└── docs/                         # 운영 가이드 및 트러블슈팅 문서
    ├── haproxy_guide.md
    ├── monitoring_guide.md
    ├── monitoring_improvement_2026-04.md
    ├── argocd-first-setup.md
    ├── subdomain-routing.md
    └── automation/               # 자동화 점검 체크리스트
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

# 온프레미스 전체 실행 (site.yml 순서대로 자동 진행)
ansible-playbook -i inventory/hosts.ini site.yml

# 개별 실행 예시
ansible-playbook -i inventory/hosts.ini 1_install-postgresql.yml
ansible-playbook -i inventory/hosts.ini 8_install-harbor.yml
ansible-playbook -i inventory/hosts.ini 13_install-haproxy.yml
```

**site.yml 실행 순서**: K8s 클러스터 → NFS → Harbor → PostgreSQL → Replication → Backup → Docker Registry 설정 → K8s 리소스 배포 → 검증 → Runner → 모니터링 에이전트 → 모니터링 스택 → HAProxy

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
| **트리거** | 온프레 `backend-hpa` `currentReplicas == maxReplicas` 감지 |
| **자동화** | automation-01 크론 (5분 간격) → `burst.sh --force` 자동 실행 |
| **전환** | Route53 가중치 onprem: 100 → 60 / cloud: 0 → 40 |
| **노드** | Karpenter가 EKS 워커 노드 자동 프로비저닝 |
| **CDC** | 버스트 시점부터 역방향 DMS (RDS → 온프레) 자동 시작 |

```bash
# 수동 실행
./k8s/scripts/burst.sh           # HPA 상태 확인 후 프롬프트
./k8s/scripts/burst.sh --force   # 강제 실행 (크론/자동화용)

# 롤백 (Route53 원복 + EKS 배포 제거)
./k8s/scripts/burst.sh --rollback
```

### S2. DR — 온프레 전체 마비 → 서울 자동 전환

| 항목 | 내용 |
|---|---|
| **트리거** | Route53 헬스체크 실패 감지 (약 90초) |
| **전환** | DNS 자동 전환 → 서울 ALB → EKS → RDS |
| **스크립트** | 별도 실행 불필요 (Route53이 자동 처리) |

> 서울 EKS 파드는 이미 RDS 엔드포인트를 바라보고 있어 DNS 전환만으로 즉시 서비스 가능합니다.

### S3. Failback — 온프레 복구 후 원복

| 항목 | 내용 |
|---|---|
| **Case A** | DB 정상 → CDC lag 확인 후 역방향 DMS 중단 → ConfigMap 원복 → 파드 재시작 |
| **Case B** | DB 손상 → `pg_basebackup` RDS→온프레 전체 복구 → Primary 승격 → DMS 재시작 |

```bash
./k8s/scripts/failback.sh
```

---

## 모니터링

Prometheus + Grafana + Loki + Alertmanager + Blackbox Exporter로 구성되며 ArgoCD를 통해 배포됩니다.

**수집 대상:**
- K8s 클러스터 내부: kube-state-metrics, Node Exporter (DaemonSet), cAdvisor
- 외부 VM: Node Exporter (db-01, db-02, proxy-01, proxy-02, bastion, storage-01)
- DB: PostgreSQL Exporter (db-01, db-02)
- 엔드포인트 프로빙: Blackbox Exporter (HAProxy)

**알람 룰 (Alertmanager → Slack):**

| 그룹 | 알람 | 심각도 |
|---|---|---|
| infra-alerts | NodeDown, DiskUsageHigh, MemoryUsageHigh | critical / warning |
| db-alerts | PostgreSQLDown, ReplicationLagHigh | critical / warning |
| service-alerts | PodCrashLooping, HAProxyDown, PodNotReady, BurstTrigger | critical / warning |

**커스텀 대시보드:** PostgreSQL 복제 지연, 쿼리 성능, 연결 수 (`k8s/monitoring/dashboards/postgres-overview.json`)

---

## 이미지 레지스트리 전략

```
GitHub Actions (CI)
  → docker build
  → 도쿄 Harbor push (nts-dr/<image>:<YYYYMMDD-githash>)
  → Harbor Replication Rule 자동 트리거
  → 서울 ECR 자동 복제
  → image-tags.yaml 자동 갱신 (PR)
```

- **이미지 태그**: `YYYYMMDD-{git-hash}` (latest 사용 금지)
- **온프레미스**: Harbor에서 pull
- **DR/Burst**: ECR에서 pull (`values-dr.yaml` override)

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
| `slack_webhook_url` | Alertmanager Slack 웹훅 | 수동 |

---

## 참고

- Tokyo NAT GW IP는 `terraform/onpre` remote state에서 자동 참조 (`nat_eip_public_ip`)
- RDS 패스워드는 AWS Secrets Manager 자동 로테이션 적용 (`manage_master_user_password = true`)
- Harbor → ECR 복제 정책: `nts-dr/**` 이미지 push 시 이벤트 기반 자동 복제
- Vault 연동은 `k8s/vault/values.yaml.j2`에 준비되어 있으며 현재 비활성 (`vault.enabled: false`)

---

## Related Repositories

| 레포 | 설명 |
|---|---|
| [2TEAM-FE](https://github.com/aodwn/2TEAM-FE) | Frontend (React) · Dockerfile 포함 |
| [2TEAM-BE](https://github.com/aodwn/2TEAM-BE) | Backend (Spring Boot) · Dockerfile 포함 |
| [2TEAM-Infra](https://github.com/aodwn/2TEAM-Infra) | IaC (Terraform · Ansible · K8s) |

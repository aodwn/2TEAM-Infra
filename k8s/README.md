# 2TEAM-Infra-K8s

> **국세청 홈페이지 재해 복구 솔루션** — Kubernetes Manifests & Failover Scripts

하이브리드 클라우드 기반 재해 복구 아키텍처의 k8s 구성 파일 및 자동화 스크립트 레포지토리입니다.
도쿄(ap-northeast-1)를 온프레미스로 가정하며, 장애 시 서울 클라우드 DR(ap-northeast-2)로 자동 전환합니다.

---

## Architecture

```
도쿄 (ap-northeast-1) — 온프레미스 시뮬 · Primary           서울 (ap-northeast-2) — 클라우드 DR
┌─────────────────────────────────────────────┐           ┌──────────────────────────────────┐
│  HAProxy + Keepalived (LB)                  │           │  ALB (장애 시 활성화)             │
│  ┌────────────────┐  ┌────────────────┐     │           │  ┌──────────────────────────┐    │
│  │   Worker-1     │  │   Worker-2     │     │◄──VPN───► │  │  Worker (Auto Scaling)   │    │
│  │  frontend 파드 │  │  backend 파드   │     │           │  │  frontend · backend      │    │
│  └────────────────┘  └────────────────┘     │           │  └──────────────────────────┘    │
│  ┌──────────────────────────────────────┐   │           │  ┌──────────────────────────┐    │
│  │  PostgreSQL Primary                  │───┼──Repl─── ►│  │  PostgreSQL Replica      │    │
│  └──────────────────────────────────────┘   │           │  └──────────────────────────┘    │
│  ┌──────────────────────────────────────┐   │           │                                  │
│  │  NFS + Harbor (t3.medium)            │───┼──Rep────► │  ECR (이미지 복제 대상)           │
│  └──────────────────────────────────────┘   │           └──────────────────────────────────┘
└─────────────────────────────────────────────┘
                    │
              Route53 Failover
              (TTL 60초 · 헬스체크 10초)
```

---

## Repository Structure

```
2TEAM-Infra-K8s/
├── k8s/
│   ├── cluster/
│   │   ├── namespaces.yaml              # prod · monitoring · cicd Namespace
│   │   └── storageclass-ebs-gp3.yaml   # EBS gp3 StorageClass (서울 DR 전용)
│   ├── prod/
│   │   ├── configmap-onprem.yaml        # 평상시 ConfigMap (도쿄 온프레미스 DB)
│   │   ├── configmap-failover.yaml      # Failover용 ConfigMap (서울 DR DB) ← terraform 3-compute apply 시 자동 생성 (.gitignore)
│   │   ├── deployments.yaml            # frontend + backend Deployment
│   │   │                               # 이미지: 도쿄 Harbor / NFS 볼륨 마운트
│   │   ├── services.yaml               # ClusterIP + postgres ExternalName
│   │   ├── ingress.yaml                # nginx-ingress (일반 + 관리자 분리)
│   │   ├── hpa-pdb.yaml                # HPA (CPU 70%) + PDB (minAvailable: 1)
│   │   └── secret.yaml                 # Git 올리지 말 것 (.gitignore 등록)
│   └── scripts/
│       ├── failover.sh                  # 도쿄 장애 → 서울 Failover (RTO 측정)
│       └── failback.sh                  # 서울 복구 후 도쿄 원복
├── ansible/
├── terraform/
├── monitoring/
└── scripts/
```

---

## Network CIDR

| 리전 | 용도 | CIDR |
|------|------|------|
| 도쿄 (온프레미스) | VPC | `172.16.0.0/16` |
| 도쿄 | Private Subnet (k8s) | `172.16.11.0/24` · `172.16.12.0/24` |
| 도쿄 | DB Subnet | `172.16.21.0/24` |
| 도쿄 | NFS + Harbor | `172.16.31.0/24` |
| 서울 (클라우드 DR) | VPC | `10.0.0.0/16` |
| 서울 | Private Subnet (k8s) | `10.0.11.0/24` · `10.0.12.0/24` |
| 서울 | DB Subnet | `10.0.21.0/24` |
| 공통 | k8s Pod Network | `192.168.0.0/16` |
| 공통 | k8s Service Network | `10.96.0.0/12` |

---

## Image Registry

| 환경 | 레지스트리 | 용도 |
|------|-----------|------|
| 도쿄 온프레미스 | Harbor (`<Harbor-IP>/nts-dr/`) | 이미지 빌드 및 저장 |
| 서울 클라우드 DR | AWS ECR | Harbor Replication 자동 복제 대상 |

**이미지 태그 전략:** `YYYYMMDD-{git-hash}` (latest 사용 금지)

**Harbor → 서울 ECR 레플리케이션 흐름:**
```
코드 push → GitHub Actions → docker build
→ 도쿄 Harbor push
→ Harbor Replication Rule 자동 트리거
→ 서울 ECR 자동 복제
```

**Harbor 인증 시크릿 생성 (클러스터 구성 후 1회 실행):**
```bash
kubectl create secret docker-registry harbor-secret \
  --docker-server=<Harbor-IP> \
  --docker-username=admin \
  --docker-password=<Harbor-PW> \
  -n prod
```

---

## Prerequisites

클러스터 구성 전 아래 도구가 설치되어 있어야 합니다.

- `kubectl` >= 1.29
- `helm` >= 3.x
- `aws-cli` >= 2.x (서울 DR 관리 시)
- Harbor 접근 권한
- AWS 계정 및 IAM 권한 (EBS CSI, ECR Pull)

---

## Getting Started

### 1. 클러스터 구성 후 필수 애드온 설치

```bash
# Calico CNI
kubectl create -f https://raw.githubusercontent.com/projectcalico/calico/v3.27.0/manifests/tigera-operator.yaml
kubectl create -f https://raw.githubusercontent.com/projectcalico/calico/v3.27.0/manifests/custom-resources.yaml

# metrics-server (HPA 필수)
kubectl apply -f https://github.com/kubernetes-sigs/metrics-server/releases/latest/download/components.yaml

# EBS CSI Driver (서울 DR 전용)
kubectl apply -k "github.com/kubernetes-sigs/aws-ebs-csi-driver/deploy/kubernetes/overlays/stable"

# nginx-ingress (Helm)
helm repo add ingress-nginx https://kubernetes.github.io/ingress-nginx
helm install ingress-nginx ingress-nginx/ingress-nginx \
  --namespace ingress-nginx --create-namespace
```

### 2. Namespace · RBAC · StorageClass 적용

```bash
kubectl apply -f k8s/cluster/namespaces.yaml
kubectl apply -f k8s/cluster/storageclass-ebs-gp3.yaml   # 서울 DR만 적용
kubectl apply -f k8s/rbac/rbac.yaml
```

### 3. Harbor 인증 시크릿 생성

```bash
kubectl create secret docker-registry harbor-secret \
  --docker-server=<Harbor-IP> \
  --docker-username=admin \
  --docker-password=<Harbor-PW> \
  -n prod
```

### 4. ConfigMap · Secret 적용

```bash
# 평상시 — 도쿄 온프레미스 DB 엔드포인트
kubectl apply -f k8s/prod/configmap-onprem.yaml -n prod

# secret.yaml은 Git에 올리지 않음 — 직접 생성
kubectl apply -f k8s/prod/secret.yaml -n prod
```

### 5. 앱 배포

```bash
kubectl apply -f k8s/prod/deployments.yaml -n prod
kubectl apply -f k8s/prod/services.yaml    -n prod
kubectl apply -f k8s/prod/ingress.yaml     -n prod
kubectl apply -f k8s/prod/hpa-pdb.yaml     -n prod

# 배포 확인
kubectl get pods -n prod
kubectl get svc  -n prod
```

---

## Failover (도쿄 장애 → 서울 DR)

도쿄 온프레미스 전체 장애 시 아래 절차를 따릅니다.

```bash
chmod +x k8s/scripts/failover.sh
./k8s/scripts/failover.sh

# 스크립트 내부 동작:
# 1. DMS CDC 태스크 동기화 상태 확인 (all.yml dms_task_arn 참조)
# 2. configmap-failover.yaml RDS 엔드포인트 확인 (terraform 3-compute apply 시 자동 생성)
# 3. kubectl context → 온프레미스 클러스터 전환
# 4. configmap-failover.yaml 적용 (DB_HOST → RDS 엔드포인트)
# 5. deployment rollout restart
# 6. rollout status 대기
# 7. RTO 자동 측정 및 rto-log.txt 기록
```

## Failback (서울 DR → 도쿄 원복)

```bash
chmod +x k8s/scripts/failback.sh
./k8s/scripts/failback.sh

# 스크립트 내부 동작:
# 1. 도쿄 서버 기동 확인 (수동 확인)
# 2. all.yml rds_endpoint · dms_task_arn 확인 (terraform 3-compute apply 시 자동 주입)
# 3. 온프레미스 DB 상태 자동 점검 (ansible pg_isready + pg_dump 무결성)
# 4-A. [DB 정상] DMS CDC lag 확인 → DMS 태스크 중단
# 4-B. [DB 손상] ansible 14_failback-db.yml 실행 (pg_basebackup 전체 복구)
# 5. kubectl context → 온프레미스 클러스터 전환
# 6. configmap-onprem.yaml 원복
# 7. deployment rollout restart
# 8. rollout status 대기
# 9. 소요 시간 기록
```

---

## TODO (인프라 구성 후 채울 것)

| 파일 | 채울 값 | 담당 |
|------|---------|------|
| `prod/configmap-onprem.yaml` | 도쿄 DB Primary 엔드포인트 | 인프라 담당 |
| `prod/configmap-failover.yaml` | **terraform 3-compute apply 시 자동 생성** (.gitignore 등록) | — |
| `prod/services.yaml` | postgres ExternalName IP (172.16.21.10) | 인프라 담당 |
| `prod/deployments.yaml` | Harbor IP · NFS 서버 IP | 인프라 담당 |
| `prod/ingress.yaml` | 실제 도메인 · VPN IP 대역 | 팀 결정 후 |
| `ansible/group_vars/all.yml` (rds_endpoint · dms_task_arn) | **terraform 3-compute apply 시 자동 주입** | — |
| `k8s/scripts/failover.sh` | kubectl context 이름 | kubeadm 설치 후 |
| `k8s/scripts/failback.sh` | kubectl context 이름 | kubeadm 설치 후 |

---

## Disaster Recovery Scenarios

| # | 시나리오 | RTO | 방식 |
|---|---------|-----|------|
| 1 | 파드 에러 (CrashLoop · OOM) | 30초~3분 | k8s 자동 재시작 |
| 2 | Worker 노드 장애 | 2~5분 | k8s 자동 재스케줄 |
| 3 | Master 노드 장애 | 15~30분 | EC2 재시작 또는 서울 Failover |
| 4 | DB Primary 장애 | 1~2분 | Streaming Replication 자동 전환 |
| **5** | **도쿄 온프레미스 전체 장애** | **15분 목표** | **서울 Failover (메인 시나리오)** |

---

## Related Repositories

| 레포 | 설명 |
|------|------|
| [2TEAM-FE](https://github.com/2Team-Sessac/2TEAM-FE) | Frontend (React) · Dockerfile 포함 |
| [2TEAM-BE](https://github.com/2Team-Sessac/2TEAM-BE) | Backend (Spring Boot) · Dockerfile 포함 |
| [2TEAM-Infra](https://github.com/2Team-Sessac/2TEAM-Infra) | IaC (Terraform · Ansible) |
| [2TEAM-Pipeline](https://github.com/2Team-Sessac/2TEAM-Pipeline) | CI/CD (GitHub Actions · Jenkins) |
| [2TEAM-Ops-Monitoring](https://github.com/2Team-Sessac/2TEAM-Ops-Monitoring) | Monitoring (Prometheus · Grafana) |

# 2TEAM-Infra CLAUDE.md
# Hybrid Cloud DR - Bare-Metal PoC (B2G)

## 프로젝트 개요
- **목적**: 온프레미스 환경을 AWS VPC로 시뮬레이션한 Hybrid Cloud DR PoC
- **리전**: ap-northeast-1 (도쿄)
- **총 노드**: 10개 (Ubuntu 22.04 LTS)
- **주요 스택**: Terraform → Ansible → Kubernetes (Kubespray) → Harbor → ArgoCD

---

## 디렉토리 구조 및 역할

```
2TEAM-Infra/
├── terraform/onpre/     # AWS 인프라 프로비저닝 (VPC, EC2, SG 등)
├── ansible/             # 서버 구성 자동화 (K8s, PostgreSQL, NFS, Harbor 등)
├── k8s/                 # Kubernetes 매니페스트 및 Helm 차트
│   ├── cluster/         # Kubespray 호스트 파일 (terraform이 자동 생성)
│   ├── prod/            # 프로덕션 배포 매니페스트
│   ├── charts/hometax/  # Helm 차트 (frontend + backend)
│   └── scripts/         # Failover/Failback 자동화 스크립트
├── .github/workflows/   # CI/CD (build-push.yml, deploy.yml)
└── docs/                # 설정 파일 레퍼런스
```

---

## 인프라 구성 정보

### 네트워크 (VPC CIDR: 10.0.0.0/16)
| 계층 | 역할 | CIDR | AZ |
|------|------|------|----|
| L1 Public | Bastion | 10.0.2.0/24 | a |
| L1 Public | Proxy (HAProxy) | 10.0.1.0/24 / 10.0.3.0/24 | a, c |
| L2 Private | App (K8s Worker) | 10.0.10.0/24 / 10.0.11.0/24 | a, c |
| L3 Private | DB (PostgreSQL) | 10.0.20.0/24 / 10.0.21.0/24 | a, c |
| L4 Private | Storage (NFS) | 10.0.40.0/24 | a |
| L6 Management | Monitoring / Automation | 10.0.50.0/24 | a |

### EC2 인스턴스
| 역할 | 타입 | 수량 | 서브넷 | 공인 IP |
|------|------|------|--------|---------|
| Bastion | t3.micro | 1 | Public-a | EIP |
| HAProxy/Keepalived | t3.medium | 2 | Public a/c | EIP (proxy[0]만) |
| K8s Worker | t3.xlarge | 2 | Private a/c | 없음 |
| PostgreSQL HA | t3.large | 2 | Private a/c | 없음 |
| NFS Storage | t3.medium | 1 | Private-a | 없음 |
| Monitoring | t3.large | 1 | Management-a | 없음 |
| Automation | t3.large | 1 | Management-a | 없음 |

- **AMI**: ami-0e467ee8344baec9e (Ubuntu 22.04 LTS, ap-northeast-1)
- **SSH Key**: hybrid-cloud-dr-key
- **관리 영역(monitoring, automation)**: 공인 IP 없음, 배스천 경유 접속 필수

### PostgreSQL
- Version: 14, DB: `hometax_db`
- Primary: db-01 (10.0.20.x), Standby: db-02 (10.0.21.x) — 스트리밍 레플리케이션
- WAL 아카이빙: S3 버킷 `nts-db-backup-2team`

### Harbor (컨테이너 레지스트리)
- 호스트: NFS/Storage 서버 (10.0.40.201)
- 이미지 경로: `10.0.40.201/nts-dr/<서비스>:<태그>` (prod 앱), `10.0.40.201/library/<이미지>:<태그>` (모니터링 스택 미러)

### Kubernetes
- Control Plane: automation-01, Worker: app-01 / app-02
- Provisioning: Kubespray (ansible/0_install-k8s.yml)
- Namespace: prod, Ingress: Nginx

---

## 작업 규칙

### Terraform
- 수정 전 반드시 `terraform plan` 결과 확인 후 진행
- 변수 하드코딩 금지 — 모든 변수는 `variables.tf`에서 관리
- `ansible/inventory/hosts.ini`와 `k8s/cluster/kubespray-hosts.yaml`는 `terraform apply` 시 자동 생성됨 (직접 수정 금지)
- `terraform.tfstate`는 레포에 포함되어 있으나 운영 환경에서는 원격 상태 저장소(S3+DynamoDB) 사용 권장

### 관리 영역 부트스트랩 워크플로우
```
1단계: terraform apply -var="management_bootstrap=true"
       → management RT에 NAT 경로 추가 → userdata 패키지 설치 완료
2단계: terraform apply
       → NAT 경로 제거 → 격리 환경 복원 (온프레미스 시뮬레이션)
```
- `management_bootstrap=true`는 초기 프로비저닝 시에만 사용

### Ansible
- 전체 스택 배포: `ansible-playbook -i inventory/hosts.ini site.yml`
- 실행 순서: K8s → NFS → Harbor → PostgreSQL → Replication → Backup → Docker Registry 설정 → K8s 리소스 → 검증 → Runner
- 로그 확인: `tail -f /var/log/ansible-deploy.log` (automation 서버)

### Kubernetes / Helm
- 배포: `helm upgrade hometax ./k8s/charts/hometax`
- Failover: `k8s/scripts/failover.sh`
- Failback: `k8s/scripts/failback.sh`

### CI/CD (GitHub Actions)
- `build-push.yml`: main/develop 푸시 시 Docker 빌드 → Harbor 푸시
- `deploy.yml`: Repository Dispatch 이벤트 수신 → Helm 배포 (self-hosted runner: automation-01)
- 필요한 GitHub Secrets: `HARBOR_IP`, `HARBOR_USER`, `HARBOR_PASSWORD`

---

## 절대 하지 말아야 할 것

- `terraform destroy`는 반드시 사용자 확인 후 실행
- main 브랜치 직접 force push 금지
- `ami_id`, `key_pair_name` 등 운영 변수 임의 수정 금지
- `management_bootstrap=true` 상태로 장시간 방치 금지 (불필요한 인터넷 노출)
- Harbor/NFS IP(10.0.40.201)가 하드코딩된 파일 수정 시 전체 영향 범위 확인

---

## 자주 쓰는 명령어

```bash
# Terraform
cd terraform/onpre
terraform plan
terraform apply
terraform apply -var="management_bootstrap=true"   # 부트스트랩 모드

# Ansible
cd ansible
ansible-playbook -i inventory/hosts.ini ping-test.yml   # 연결 테스트
ansible-playbook -i inventory/hosts.ini site.yml        # 전체 배포

# SSH 접속 (배스천 경유)
ssh -i hybrid-cloud-dr-key.pem ubuntu@<bastion-EIP>
ssh -J ubuntu@<bastion-EIP> ubuntu@<private-IP>

# 로그 확인
tail -f /var/log/ansible-deploy.log      # automation 서버
tail -f /var/log/cloud-init-output.log   # 모든 서버 userdata 로그

# K8s
kubectl get pods -n prod
helm upgrade hometax ./k8s/charts/hometax --set frontend.image.tag=<tag>
```

---

## 주의사항

- `admin_ssh_cidrs` 변수에 관리자 실제 IP 설정 확인 (현재: 211.34.202.232/32)
- Harbor/NFS 서버 IP는 `terraform output` 또는 AWS 콘솔에서 확인
- DR 복구 시 `ansible/6_restore-to-rds.yml` 사용 (RDS 엔드포인트 설정 확인 필요)

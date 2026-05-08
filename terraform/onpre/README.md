# Hybrid Cloud DR – NTS Hometax Modernization
## Terraform Infrastructure (Simulated On-Premises on AWS)

---

### 아키텍처 개요

```
┌──────────────────────────────────────────────────────────────────────┐
│            VPC  10.0.0.0/16  +  Secondary 10.10.0.0/16              │
│                                                                      │
│  ┌── PUBLIC (IGW) ────────────────────────────────────────────────┐  │
│  │  proxy_a   10.0.1.0/24   (HAProxy+Keepalived, AZ-a) + NAT GW  │  │
│  │  proxy_c   10.0.3.0/24   (HAProxy+Keepalived, AZ-c)           │  │
│  │  bastion_a 10.0.2.0/24   (Bastion × 1 + EIP, AZ-a)           │  │
│  └────────────────────────────────────────────────────────────────┘  │
│                                                                      │
│  ┌── PRIVATE (NAT) ───────────────────────────────────────────────┐  │
│  │  app_a/c   10.0.10/11.0/24  (K8s Worker × 2, AZ-a/c)         │  │
│  │  db_a/c    10.0.20/21.0/24  (DB × 2 Active/Standby, AZ-a/c)  │  │
│  │  storage_a 10.0.40.0/24     (NFS Storage × 1, AZ-a)          │  │
│  └────────────────────────────────────────────────────────────────┘  │
│                                                                      │
│  ┌── MANAGEMENT (격리) ───────────────────────────────────────────┐  │
│  │  management_a  10.0.50.0/24  (Monitoring × 1, Automation × 1) │  │
│  │  control_plane 10.10.0.0/24  (K8s CP Secondary CIDR, AZ-a)   │  │
│  └────────────────────────────────────────────────────────────────┘  │
└──────────────────────────────────────────────────────────────────────┘
```

### 파일 구조

| 파일 | 역할 |
|------|------|
| `main.tf` | Provider 설정, 공통 locals (태그) |
| `variables.tf` | 모든 입력 변수 정의 |
| `vpc.tf` | VPC, IGW, NAT GW, EIP |
| `subnets.tf` | 서브넷 9개 + 라우팅 테이블 |
| `security_groups.tf` | SG 6개 — 모든 규칙 inline 통합 (standalone `aws_security_group_rule` 사용 금지) |
| `iam.tf` | automation EC2 IAM Role (Route53 가중치 조정, EKS 접근) |
| `iam_proxy.tf` | proxy-01 IAM Role — Let's Encrypt DNS-01 certbot용 Route53 권한 |
| `instances.tf` | EC2 10대 (Bastion 1, Proxy 2, App 2, DB 2, Monitoring 1, Storage 1, Automation 1) |
| `outputs.tf` | 주요 리소스 ID / IP 출력 (db_primary_private_ip 포함 — DMS 소스 자동 주입) |
| `terraform.tfvars.example` | 변수 값 예시 (복사 후 수정) |

### 1. 사전 준비

**Windows (PowerShell)**
```powershell
# 1. AWS CLI 자격증명 설정
aws configure

# 2. EC2 Key Pair 생성 (이미 있으면 skip)
aws ec2 create-key-pair `
  --key-name hybrid-cloud-dr-key `
  --query 'KeyMaterial' `
  --output text | Out-File -Encoding ascii hybrid-cloud-dr-key.pem

# 3. pem 파일 권한 설정 — Windows OpenSSH 필수 요건
#    BUILTIN\Users 등 다른 계정이 접근 가능하면 SSH가 키를 무시하고 접속 실패함
icacls hybrid-cloud-dr-key.pem /inheritance:r
icacls hybrid-cloud-dr-key.pem /grant:r "$($env:USERNAME):(R)"

# 적용 확인 — 본인 계정만 표시되어야 함
icacls hybrid-cloud-dr-key.pem

# 4. 변수 파일 준비
Copy-Item terraform.tfvars.example terraform.tfvars
# 아래 항목 수정 필요:
#   admin_ssh_cidrs  — 운영자 공인 IP
#   key_pair_name    — EC2 키페어 이름
#   ami_id           — Ubuntu AMI ID
#   github_token     — GitHub PAT (repo 권한) — git clone 인증용, 절대 커밋 금지
```

**macOS (bash)**
```bash
# 1. AWS CLI 자격증명 설정
aws configure

# 2. EC2 Key Pair 생성 (이미 있으면 skip)
aws ec2 create-key-pair \
  --key-name hybrid-cloud-dr-key \
  --query 'KeyMaterial' \
  --output text > hybrid-cloud-dr-key.pem

# 3. pem 파일 권한 설정
chmod 600 hybrid-cloud-dr-key.pem

# 4. 변수 파일 준비
cp terraform.tfvars.example terraform.tfvars
# 아래 항목 수정 필요:
#   admin_ssh_cidrs  — 운영자 공인 IP
#   key_pair_name    — EC2 키페어 이름
#   ami_id           — Ubuntu AMI ID
#   github_token     — GitHub PAT (repo 권한) — git clone 인증용, 절대 커밋 금지
```

### 1-1. 클라우드 연동 변수 (cloud terraform 선행 필요)

automation EC2는 `/usr/local/bin/eks-kubeconfig-sync.sh` 크론(5분 간격)으로 EKS kubeconfig를 자동 등록합니다.
cloud를 onpre보다 나중에 apply해도 EKS 생성 후 최대 5분 내 자동 등록됩니다.
cloud를 먼저 apply하면 부팅 시점에 바로 등록됩니다.

**Windows (PowerShell)**
```powershell
# cloud output 확인
cd ..\cloud
terraform output eks_cluster_name   # 예: hometax-eks-prod

# onpre apply 시 변수 전달 (기본값 "hometax-eks-prod"와 다를 경우에만)
cd ..\onpre
terraform apply -var="eks_cluster_name=$(cd ..\cloud; terraform output -raw eks_cluster_name)"
```

**macOS (bash)**
```bash
# cloud output 확인
cd ../cloud
terraform output eks_cluster_name   # 예: hometax-eks-prod

# onpre apply 시 변수 전달 (기본값 "hometax-eks-prod"와 다를 경우에만)
cd ../onpre
terraform apply -var="eks_cluster_name=$(cd ../cloud && terraform output -raw eks_cluster_name)"
```

| 변수 | 기본값 | 설명 |
|---|---|---|
| `eks_cluster_name` | `hometax-eks-prod` | 서울 EKS 클러스터 이름 |
| `eks_cluster_region` | `ap-northeast-2` | 서울 EKS 리전 |

> **기본값 그대로면 변수 생략 가능** — 기본값이 실제 클러스터 이름과 동일하면 `terraform apply`만 실행해도 됩니다.

---

### 2. 배포 절차

```powershell
# 1단계: 부트스트랩 모드로 배포 (management 영역 NAT 허용 → userdata 패키지 설치)
terraform init
terraform validate
terraform apply -var="management_bootstrap=true"

# ↓ 아래 '배포 후 수동 작업 순서' (Step 1~5) 진행 후

# 2단계: 격리 환경으로 전환 (NAT 제거 → 온프레미스 시뮬레이션 완성)
terraform apply   # management_bootstrap 기본값 false 적용
```

> **참고**: `management_bootstrap=true`로 생성된 인스턴스는 userdata가 완료된 후 `terraform apply`(기본값 false)로 NAT만 제거됩니다. 인스턴스와 EBS 데이터는 영향 없습니다.

### 2-1 데모 / 이미지 Pull 시 NAT 임시 개방

management 영역(monitoring-01, automation-01)에서 외부 레지스트리(Docker Hub, Harbor 등) 접근이 필요할 때:

```powershell
# NAT 열기
terraform apply -var="management_bootstrap=true"

# 필요한 작업 수행 (이미지 pull, 패키지 설치 등)
# ...

# NAT 닫기 (격리 복원)
terraform apply
```

### 3. SSH 키 배포 (automation-01 → 전체 노드 SSH 접근)

**동작 원리**

| 키 종류 | 처리 주체 | 대상 |
|---|---|---|
| 공개키 | Terraform 자동 등록 (`key_name` 파라미터) | 모든 노드 `~/.ssh/authorized_keys` |
| 개인키 | 수동 SCP 복사 | automation-01 `~/.ssh/id_rsa` 에만 |

Kubespray는 automation-01의 `~/.ssh/id_rsa`(개인키)로 worker 노드에 SSH 접속하고,
worker 노드는 `authorized_keys`에 등록된 공개키로 인증을 허용합니다.

> **⚠️ 주의 — automation-01에서 `ssh-keygen` 사용 금지**
>
> automation-01 접속 후 `ssh-keygen`으로 새 키를 생성하면,
> 새 공개키가 worker 노드의 `authorized_keys`에 없어 Kubespray SSH 인증이 실패합니다.
> 반드시 EC2 key pair(`hybrid-cloud-dr-key.pem`)를 그대로 복사해서 사용하세요.

**Windows (PowerShell)**
```powershell
# 1. IP 확인
$BASTION_IP    = $(terraform output -raw bastion_public_ip)
$AUTOMATION_IP = $(terraform output -raw automation_private_ip)

# 2. 베스천 → automation 포트 연결 확인
ssh -i hybrid-cloud-dr-key.pem -o IdentitiesOnly=yes ubuntu@$BASTION_IP "nc -zv $AUTOMATION_IP 22"

# 3. automation-01에 개인키 복사 (ProxyCommand 경유)
scp -i hybrid-cloud-dr-key.pem `
    -o IdentitiesOnly=yes `
    -o "ProxyCommand=ssh -i hybrid-cloud-dr-key.pem -o IdentitiesOnly=yes -W %h:%p ubuntu@$BASTION_IP" `
    hybrid-cloud-dr-key.pem `
    "ubuntu@${AUTOMATION_IP}:~/.ssh/id_rsa"

# 4. 권한 설정 (Windows scp는 0444로 복사 → chmod 600 필수)
ssh -i hybrid-cloud-dr-key.pem `
    -o IdentitiesOnly=yes `
    -o "ProxyCommand=ssh -i hybrid-cloud-dr-key.pem -o IdentitiesOnly=yes -W %h:%p ubuntu@$BASTION_IP" `
    ubuntu@$AUTOMATION_IP `
    "chmod 600 ~/.ssh/id_rsa"
```

**macOS (bash)**
```bash
# 1. IP 확인
BASTION_IP=$(terraform output -raw bastion_public_ip)
AUTOMATION_IP=$(terraform output -raw automation_private_ip)

# 2. 베스천 → automation 포트 연결 확인
ssh -i hybrid-cloud-dr-key.pem -o IdentitiesOnly=yes ubuntu@$BASTION_IP "nc -zv $AUTOMATION_IP 22"

# 3. automation-01에 개인키 복사 (ProxyCommand 경유)
scp -i hybrid-cloud-dr-key.pem \
    -o IdentitiesOnly=yes \
    -o "ProxyCommand=ssh -i hybrid-cloud-dr-key.pem -o IdentitiesOnly=yes -W %h:%p ubuntu@$BASTION_IP" \
    hybrid-cloud-dr-key.pem \
    "ubuntu@${AUTOMATION_IP}:~/.ssh/id_rsa"

# 4. 권한 설정
ssh -i hybrid-cloud-dr-key.pem \
    -o IdentitiesOnly=yes \
    -o "ProxyCommand=ssh -i hybrid-cloud-dr-key.pem -o IdentitiesOnly=yes -W %h:%p ubuntu@$BASTION_IP" \
    ubuntu@$AUTOMATION_IP \
    "chmod 600 ~/.ssh/id_rsa"
```

> **참고 — ProxyJump 대신 ProxyCommand를 사용하는 이유**
>
> Windows OpenSSH에서 `-J`(ProxyJump) 사용 시 `-i` 로 지정한 키가 대상 서버에 전달되지 않아
> 인증에 실패하는 경우가 있습니다. ProxyCommand는 베스천과 대상 서버 각각에 키를
> 명시적으로 지정할 수 있어 Windows 환경에서 안정적으로 동작합니다.
> macOS에서는 ProxyJump(`-J`)도 동작하지만 일관성을 위해 ProxyCommand를 사용합니다.

**automation-01 직접 접속 (이후 Kubespray 작업 시)**

Windows:
```powershell
ssh -i hybrid-cloud-dr-key.pem `
    -o IdentitiesOnly=yes `
    -o "ProxyCommand=ssh -i hybrid-cloud-dr-key.pem -o IdentitiesOnly=yes -W %h:%p ubuntu@$BASTION_IP" `
    ubuntu@$AUTOMATION_IP
```

macOS:
```bash
ssh -i hybrid-cloud-dr-key.pem \
    -o IdentitiesOnly=yes \
    -o "ProxyCommand=ssh -i hybrid-cloud-dr-key.pem -o IdentitiesOnly=yes -W %h:%p ubuntu@$BASTION_IP" \
    ubuntu@$AUTOMATION_IP
```

---

### 4. 배포 후 수동 작업 순서

`terraform apply tfplan` (부트스트랩 모드, NAT 열린 상태) 완료 후 아래 순서로 진행합니다. Step 5에서 NAT를 닫습니다.

#### Step 1. SSH 키 복사 (위 섹션 참고)

#### Step 2. Harbor 인증서 — Worker 노드 등록

Worker 노드(app-01, app-02)에서 Harbor 이미지를 pull하려면
Harbor 자체 서명 인증서를 containerd에 등록해야 합니다.

**Windows (PowerShell)**
```powershell
# Storage(Harbor) 서버에서 인증서 가져오기
$STORAGE_IP = $(terraform output -raw storage_private_ip)

scp -i hybrid-cloud-dr-key.pem `
    -o IdentitiesOnly=yes `
    -o "ProxyCommand=ssh -i hybrid-cloud-dr-key.pem -o IdentitiesOnly=yes -W %h:%p ubuntu@$BASTION_IP" `
    "ubuntu@${STORAGE_IP}:/opt/harbor-certs/harbor.crt" "$env:TEMP\harbor.crt"

# Worker 노드 각각에 인증서 등록
$WORKER_IPS = terraform output -json app_private_ips | jq -r '.[]'
foreach ($WORKER_IP in $WORKER_IPS) {
  scp -i hybrid-cloud-dr-key.pem `
      -o IdentitiesOnly=yes `
      -o "ProxyCommand=ssh -i hybrid-cloud-dr-key.pem -o IdentitiesOnly=yes -W %h:%p ubuntu@$BASTION_IP" `
      "$env:TEMP\harbor.crt" "ubuntu@${WORKER_IP}:/tmp/harbor.crt"

  $remoteCmd = @"
sudo mkdir -p /etc/containerd/certs.d/$STORAGE_IP
sudo cp /tmp/harbor.crt /etc/containerd/certs.d/$STORAGE_IP/harbor.crt
sudo tee /etc/containerd/certs.d/$STORAGE_IP/hosts.toml <<EOF
server = "https://$STORAGE_IP"
[host."https://$STORAGE_IP"]
  capabilities = ["pull", "resolve"]
  ca = "/etc/containerd/certs.d/$STORAGE_IP/harbor.crt"
EOF
sudo systemctl restart containerd
"@
  ssh -i hybrid-cloud-dr-key.pem `
      -o IdentitiesOnly=yes `
      -o "ProxyCommand=ssh -i hybrid-cloud-dr-key.pem -o IdentitiesOnly=yes -W %h:%p ubuntu@$BASTION_IP" `
      "ubuntu@$WORKER_IP" $remoteCmd
}
```

**macOS (bash)**
```bash
# Storage(Harbor) 서버에서 인증서 가져오기
STORAGE_IP=$(terraform output -raw storage_private_ip)

scp -i hybrid-cloud-dr-key.pem \
    -o IdentitiesOnly=yes \
    -o "ProxyCommand=ssh -i hybrid-cloud-dr-key.pem -o IdentitiesOnly=yes -W %h:%p ubuntu@$BASTION_IP" \
    "ubuntu@${STORAGE_IP}:/opt/harbor-certs/harbor.crt" /tmp/harbor.crt

# Worker 노드 각각에 인증서 등록
for WORKER_IP in $(terraform output -json app_private_ips | jq -r '.[]'); do
  scp -i hybrid-cloud-dr-key.pem \
      -o IdentitiesOnly=yes \
      -o "ProxyCommand=ssh -i hybrid-cloud-dr-key.pem -o IdentitiesOnly=yes -W %h:%p ubuntu@$BASTION_IP" \
      /tmp/harbor.crt "ubuntu@${WORKER_IP}:/tmp/harbor.crt"

  ssh -i hybrid-cloud-dr-key.pem \
      -o IdentitiesOnly=yes \
      -o "ProxyCommand=ssh -i hybrid-cloud-dr-key.pem -o IdentitiesOnly=yes -W %h:%p ubuntu@$BASTION_IP" \
      "ubuntu@$WORKER_IP" bash -s << EOF
sudo mkdir -p /etc/containerd/certs.d/$STORAGE_IP
sudo cp /tmp/harbor.crt /etc/containerd/certs.d/$STORAGE_IP/harbor.crt
sudo tee /etc/containerd/certs.d/$STORAGE_IP/hosts.toml > /dev/null << TOML
server = "https://$STORAGE_IP"
[host."https://$STORAGE_IP"]
  capabilities = ["pull", "resolve"]
  ca = "/etc/containerd/certs.d/$STORAGE_IP/harbor.crt"
TOML
sudo systemctl restart containerd
EOF
done
```

#### Step 3. K8s 클러스터 구성 (Kubespray)

automation-01에서 진행합니다. SSH 키 복사(Step 1)가 완료된 후 실행해야 합니다.

**Windows (PowerShell)**
```powershell
# automation-01 접속
ssh -i hybrid-cloud-dr-key.pem `
    -o IdentitiesOnly=yes `
    -o "ProxyCommand=ssh -i hybrid-cloud-dr-key.pem -o IdentitiesOnly=yes -W %h:%p ubuntu@$BASTION_IP" `
    ubuntu@$AUTOMATION_IP
```

**macOS (bash)**
```bash
# automation-01 접속
ssh -i hybrid-cloud-dr-key.pem \
    -o IdentitiesOnly=yes \
    -o "ProxyCommand=ssh -i hybrid-cloud-dr-key.pem -o IdentitiesOnly=yes -W %h:%p ubuntu@$BASTION_IP" \
    ubuntu@$AUTOMATION_IP
```

```bash
# automation-01 내부에서 (bash)
cd ~/kubespray
source venv/bin/activate
ansible-playbook -i ~/2TEAM-Infra/k8s/cluster/kubespray-hosts.yaml \
  --become --become-user=root cluster.yml
```

> Worker 노드가 join에 실패하면 수동 join 명령어를 사용합니다.
> ```bash
> # Control Plane에서
> kubeadm token create --print-join-command
> # Worker에서 IP를 127.0.0.1 → Control Plane IP로 수정 후 실행
> ```

#### Step 4. K8s 네임스페이스 및 시크릿 생성

**Windows (PowerShell)**
```powershell
kubectl create namespace prod

# Harbor 이미지 pull 시크릿
kubectl create secret docker-registry harbor-secret `
  --docker-server=$STORAGE_IP `
  --docker-username=admin `
  --docker-password=Harbor12345 `
  -n prod

# DB 접속 시크릿
kubectl create secret generic app-secret `
  --from-literal=DB_USERNAME=hometax `
  --from-literal=DB_PASSWORD=hometax `
  -n prod
```

**macOS (bash)**
```bash
kubectl create namespace prod

# Harbor 이미지 pull 시크릿
kubectl create secret docker-registry harbor-secret \
  --docker-server=$STORAGE_IP \
  --docker-username=admin \
  --docker-password=Harbor12345 \
  -n prod

# DB 접속 시크릿
kubectl create secret generic app-secret \
  --from-literal=DB_USERNAME=hometax \
  --from-literal=DB_PASSWORD=hometax \
  -n prod
```

#### Step 5. GitHub Actions Self-Hosted Runner 등록

automation-01에 runner 바이너리는 userdata로 자동 설치됩니다.
토큰은 1시간 후 만료되므로 배포 후 수동으로 등록합니다.

> GitHub 레포에서 토큰 발급: **Settings → Actions → Runners → New self-hosted runner**

**Windows (PowerShell)**
```powershell
# automation-01 접속
ssh -i hybrid-cloud-dr-key.pem `
    -o IdentitiesOnly=yes `
    -o "ProxyCommand=ssh -i hybrid-cloud-dr-key.pem -o IdentitiesOnly=yes -W %h:%p ubuntu@$BASTION_IP" `
    ubuntu@$AUTOMATION_IP
```

**macOS (bash)**
```bash
# automation-01 접속
ssh -i hybrid-cloud-dr-key.pem \
    -o IdentitiesOnly=yes \
    -o "ProxyCommand=ssh -i hybrid-cloud-dr-key.pem -o IdentitiesOnly=yes -W %h:%p ubuntu@$BASTION_IP" \
    ubuntu@$AUTOMATION_IP
```

```bash
# automation-01 내부에서 (bash)
cd ~/actions-runner

# runner 등록
./config.sh --url https://github.com/OWNER/REPO --token TOKEN

# 서비스 등록 및 시작
sudo ./svc.sh install ubuntu
sudo ./svc.sh start

# 상태 확인
sudo ./svc.sh status
```

> **참고 — runner 바이너리 설치 확인**
> ```bash
> ls ~/actions-runner/config.sh   # 파일이 없으면 userdata 미완료
> ```

---

#### Step 6. NAT 격리 전환

모든 패키지 설치 및 이미지 pull 완료 후 management 영역을 격리합니다.

**Windows (PowerShell)**
```powershell
# 로컬에서 (기본값 false가 적용되어 Management NAT 경로만 제거됨)
terraform apply
```

**macOS (bash)**
```bash
# 로컬에서 (기본값 false가 적용되어 Management NAT 경로만 제거됨)
terraform apply
```

### 정리 (팀원 공통 절차)

#### 1. 최신 코드 및 S3 state 연결

```bash
# Windows / macOS 공통
git pull
cd terraform/onpre
terraform init        # 처음 또는 .terraform 디렉토리 없을 때
```

#### 2. DynamoDB 락 확인 (lock 에러 발생 시)

```bash
# Windows / macOS 공통
# 락 에러 메시지의 ID 값으로 해제
terraform force-unlock <LOCK_ID>
# "Do you really want to force-unlock?" → yes 입력
```

> **락 에러가 반복되는 경우**: 이전 apply/destroy가 비정상 종료된 것. force-unlock 후 재시도.

#### 3. Destroy

```bash
# Windows / macOS 공통
terraform destroy
```

> **10분 이상 멈추는 경우**: apply 도중 취소된 리소스가 `pending` 상태로 남아 대기 중인 것. 그냥 기다리면 완료됨.
>
> **콘솔에서 수동 삭제한 경우**: EC2 → NAT GW → EIP → SG → 서브넷 → RT → IGW → VPC 순으로 삭제 후 아래 명령으로 S3 state와 DynamoDB 체크섬 초기화 필요.
>
> **Windows (PowerShell)**
> ```powershell
> aws s3 rm s3://2team-terraform-state/onpre/terraform.tfstate --region ap-northeast-1
> '{"LockID":{"S":"2team-terraform-state/onpre/terraform.tfstate-md5"}}' | Out-File -Encoding utf8 key.json
> aws dynamodb delete-item --table-name 2team-terraform-lock --key file://key.json --region ap-northeast-1
> ```
>
> **macOS (bash)**
> ```bash
> aws s3 rm s3://2team-terraform-state/onpre/terraform.tfstate --region ap-northeast-1
> echo '{"LockID":{"S":"2team-terraform-state/onpre/terraform.tfstate-md5"}}' > key.json
> aws dynamodb delete-item --table-name 2team-terraform-lock --key file://key.json --region ap-northeast-1
> ```

### 보안 그룹 트래픽 흐름

```
Internet
  │  HTTP(80) / HTTPS(443)
  ▼
[Proxy SG]  ←── SSH (Bastion SG only)
  │  :31080 (ingress-nginx NodePort)  ← 주의: 30080 아님
  ▼
[App SG]    ←── SSH (Bastion SG only)
  │  :5432 (DB)   :2049 (NFS/Storage)
  ▼
[DB SG]     ←── SSH (Bastion SG only)
  │  :5432 ←── 서울 클라우드 VPC (172.20.0.0/16) — DMS CDC 수신
[Storage SG]←── SSH (Bastion SG only)

[Monitoring SG] ←── SSH (Bastion SG only)
  └── scrapes :9100/:9187 from App / DB / Storage
```

> **SG 코드 작성 규칙**: `security_groups.tf`는 모든 규칙을 `aws_security_group` 리소스의 inline `ingress`/`egress` 블록으로 관리합니다.
> standalone `aws_security_group_rule`을 혼용하면 `terraform apply` 시 inline 규칙이 standalone 규칙을 덮어써 규칙이 유실됩니다.
> 순환 참조(proxy↔app 등)는 CIDR 블록으로 대체하고, 자기 참조는 `self = true`를 사용합니다.

> **proxy IAM 초기 import**: proxy-01 EC2가 콘솔에서 수동으로 먼저 생성된 경우:
> ```bash
> terraform import aws_iam_role.proxy_route53 ec2-proxy-route53-role
> terraform import aws_iam_instance_profile.proxy_route53 ec2-proxy-route53-role
> ```

### 주요 설계 결정 사항

1. **VPC CIDR `10.0.0.0/8`**: 10.0.x.x와 10.10.x.x 대역을 단일 VPC 내 수용.
2. **Secondary CIDR association**: Control-Plane 서브넷(`10.10.0.0/24`)은 VPC Secondary CIDR(`10.10.0.0/16`)로 추가.
3. **NAT Gateway 위치**: Proxy 서브넷에 배치하여 Private 서브넷의 아웃바운드 인터넷 경로 제공.
4. **Bastion EIP 분리**: NAT EIP와 Bastion EIP를 별도로 관리.
5. **SG 간 참조(Source SG)**: CIDR 기반 내부 규칙 최소화 → 최소 권한 원칙 적용.
6. **EBS 암호화**: 모든 볼륨 `encrypted = true`.
7. **DB/Storage/Monitoring 데이터 볼륨**: PoC 환경에서는 `delete_on_termination = true` (destroy 시 자동 삭제). 운영 전환 시 `false`로 변경 필요.
8. **Control Plane 서브넷**: K8s Pod CIDR(10.244.0.0/16)과 운영 서브넷 간 충돌 방지를 위해 Secondary CIDR(10.10.0.0/16)에 별도 서브넷 구성. automation-01이 Control Plane 역할.

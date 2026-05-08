# terraform/cloud — 서울 클라우드 인프라 설계 설명

## NTS Hometax Modernization · B2G Hybrid Cloud DR (CSAP)

---

## 1. 왜 이 구조로 짰는가

이 Terraform 코드는 **온프레미스(도쿄) 장애 시 서울 클라우드로 자동 전환**되는 DR(Disaster Recovery) 환경을 구성합니다.
CSAP(클라우드 보안인증제) 요건을 충족하면서, 단일 코드베이스로 실제 환경과 테스트 환경을 모두 지원하도록 설계했습니다.

### 핵심 설계 원칙

| 원칙 | 내용 |
|---|---|
| **변수 하나로 환경 전환** | `connectivity_mode` 변수만 바꿔서 VPN/Peering/Direct Connect 전환 |
| **Internal ALB** | ALB를 인터넷에 노출하지 않고 CloudFront VPC Origin으로만 연결 |
| **CSAP 감사 로그** | CloudTrail + AWS Config 필수 — 온프레미스 모니터링으로 대체 불가 |
| **Zero-Downtime DR** | Route53 Failover로 DNS 자동 전환 (RTO 목표 5분 이내) |
| **최소 권한 원칙** | 모든 SG, IAM 정책을 용도별로 분리 |

---

## 2. 전체 트래픽 흐름

```
사용자 요청
    │
    ▼
Route53 (DNS Failover)
    │  온프레미스 헬스체크 실패 시 → 서울 ALB로 자동 전환
    ▼
CloudFront (CDN / HTTPS 강제)
    │  PriceClass_200 (아시아 포함)
    │  WAF WebACL 연결
    ▼
WAF (us-east-1)
    │  CommonRuleSet / SQLiRuleSet / KnownBadInputsRuleSet / Rate-Limit 2000req/5min
    ▼
Internal ALB (VPC Origin 경유 — 인터넷 미노출)
    │  /actuator/health 헬스체크
    ▼
EKS (t3.xlarge × 2, Private Subnet)
    │
    ▼
RDS PostgreSQL 14 (db.t3.medium Multi-AZ, DB Subnet)
```

---

## 3. 모듈별 설계 이유

### 3-1. VPC (`modules/vpc/`)

```
Public Subnet  × 3 (AZ-a/b/c) — EIP, NAT Gateway
Private Subnet × 3 (AZ-a/b/c) — EKS 노드, ALB
DB Subnet      × 3 (AZ-a/b/c) — RDS Multi-AZ
CIDR: 172.20.0.0/16
```

**왜 172.20.0.0/16인가?**
온프레미스(도쿄) VPC CIDR `10.0.0.0/16`과 겹치지 않아야 VPN/Peering 연결 시 라우팅 충돌이 없습니다.

**NAT Gateway 단일화 (`single_nat_gateway = true`)**
테스트 환경 기준 비용 절감 ($127 → $42/월). 운영 환경에서는 AZ별 3개로 복원 권장.

**VPC Flow Log → S3**
CloudWatch 대신 S3로 보내는 이유: CSAP 요건상 장기 보관이 필요하고 S3가 비용이 저렴합니다.

---

### 3-2. WAF (`modules/waf/`)

**왜 us-east-1인가?**
CloudFront에 연결하는 WAF는 AWS 정책상 반드시 `us-east-1`에 생성해야 합니다.
그래서 `main.tf`에서 `provider "aws" { alias = "us_east_1" }`를 별도로 선언하고,
WAF 모듈 호출 시 `providers = { aws = aws.us_east_1 }`로 명시적으로 전달했습니다.

**규칙 4개 구성 이유**

| 규칙 | 이유 |
|---|---|
| CommonRuleSet | OWASP 기본 공격 차단 (XSS, 경로 순회 등) |
| SQLiRuleSet | DB 공격 차단 — PostgreSQL 직접 접근 시도 방어 |
| KnownBadInputsRuleSet | Log4Shell, Spring4Shell 등 알려진 취약점 페이로드 차단 |
| Rate-based (2000/5min) | 단일 IP 과부하 차단 — DR 전환 시 트래픽 폭주 대비 |

---

### 3-3. CloudFront (`modules/cloudfront/`)

**VPC Origin을 쓴 이유**
Internal ALB는 인터넷에서 접근할 수 없습니다. CloudFront VPC Origin 기능을 사용하면
CloudFront가 AWS 내부 네트워크를 통해 Internal ALB에 직접 연결할 수 있습니다.
→ ALB를 퍼블릭으로 노출할 필요가 없어 보안이 강화됩니다.

**정적 파일은 S3 Origin 별도 처리**
`/static/*` 경로는 S3에서 직접 응답 → EKS 부하 감소, 비용 절감.

---

### 3-4. EKS (`modules/eks/`)

**Private Endpoint only**
```hcl
cluster_endpoint_public_access  = false
cluster_endpoint_private_access = true
```
EKS API 서버를 인터넷에 노출하지 않습니다. automation EC2(온프레미스)가 VPN/Peering을 통해 Private Endpoint로만 접근합니다.

**Karpenter IAM만 Terraform에서 설정하는 이유**
Karpenter의 실제 스케일링 정책(NodePool, EC2NodeClass)은 Kubernetes 리소스(yaml)로 관리합니다.
Terraform은 Karpenter가 EC2를 제어할 수 있는 IAM Role/Pod Identity만 사전 생성합니다.

**AWS Load Balancer Controller (AWS LBC) IAM**
CloudFront VPC Origin은 SG가 있는 NLB만 지원합니다. in-tree NLB 프로비저너는 SG를 붙이지 못하므로
AWS LBC가 필수입니다. Terraform은 Pod Identity 기반 IAM Role/Policy를 생성하고,
실제 설치는 `k8s/scripts/setup-nginx-ingress.sh` 에서 수행합니다 (EKS private endpoint 제약).

**인스턴스 타입: t3.xlarge (테스트)**
데모 환경에서 CPU 버스트 성능으로 충분합니다. 운영 DR 환경에서는 m5.xlarge 권장 (고정 성능).

---

### 3-5. RDS (`modules/rds/`)

**Secrets Manager 연동 이유**
RDS 패스워드를 Terraform state 파일에 평문으로 저장하면 S3 state가 유출될 경우 DB가 노출됩니다.
`manage_master_user_password = true` 설정으로 AWS가 패스워드를 자동 생성하고 Secrets Manager에 저장합니다.

**온프레미스 CDC 수신 구조**
온프레미스 DB Primary → DB Replica → RDS PostgreSQL 방향으로 CDC(실시간 동기화)를 수신합니다.
RDS SG에 온프레미스 CIDR(`onprem_cidr`)에서 5432 포트 인바운드를 허용한 이유입니다.

**인스턴스 타입: db.t3.medium (테스트)**
운영 환경에서는 db.r6g.xlarge 권장 (메모리 최적화, PostgreSQL 워크로드에 적합).

---

### 3-6. Route53 (`modules/route53/`)

**Weighted + Failover 레코드 구조**
```
core-flow.site
    ├── onprem(weight=70) → 온프레미스 HAProxy VIP (헬스체크 연결)
    └── cloud (weight=30) → 서울 ALB (온프레미스 헬스체크 실패 시 100% 전환)
```
평상시 온프레미스 70 / 클라우드 30으로 Burst 분산하고, 온프레미스 장애 시 클라우드로 자동 전환합니다.

**헬스체크 설정**
- 30초 간격, 3회 실패 시 Unhealthy → 약 90초 후 DNS 전환
- `HTTPS:443:/` — HAProxy port 80은 301 리다이렉트 전용이므로 HTTP 헬스체크 불가
  - 포트 80 헬스체크는 301 응답으로 항상 Unhealthy 판정 → `HTTPS:443:/`으로 변경

**Private Hosted Zone 이유**
`internal.hometax.go.kr`는 VPC 내부에서만 해석됩니다. 인터넷에서 이 도메인으로 접근할 수 없어 내부 API 보호.

---

### 3-7. DMS (`modules/dms/`)

**역할**
온프레미스 PostgreSQL Primary → 서울 RDS로 `full-load-and-cdc` 실시간 복제합니다.

**패스워드 자동화**

| 엔드포인트 | 패스워드 처리 |
|---|---|
| 소스 (온프레미스 DB) | SSM Parameter Store `/hometax/onprem/db-password` — `3-compute/main.tf`에서 자동 생성 |
| 타겟 (RDS) | `secrets_manager_arn` + `secrets_manager_access_role_arn` — RDS Secrets Manager 직접 인증 (패스워드 변수 불필요) |

**주의사항**
- `aws_iam_role` 이름 `dms-vpc-role`은 AWS 고정 이름 — 기존 생성된 경우 import 필요:
  ```bash
  terraform import module.dms.aws_iam_role.dms_vpc dms-vpc-role
  terraform import module.dms.aws_iam_role_policy_attachment.dms_vpc \
    "dms-vpc-role/arn:aws:iam::aws:policy/service-role/AmazonDMSVPCManagementRole"
  ```
- Secrets Manager 연동 trust policy는 **리전별 서비스 프린시플** 필수:
  `dms.ap-northeast-2.amazonaws.com` (글로벌 `dms.amazonaws.com` 사용 시 400 오류)
- 온프레미스 PostgreSQL 사전 설정 필요: `wal_level=logical`, `max_replication_slots=5`, `max_wal_senders=10`

---

### 3-8. Connectivity (`modules/connectivity/`)

**왜 3가지 모드를 분기로 구현했는가?**

실제 운영 환경은 Direct Connect(전용선)지만, 테스트 중에 전용선을 개통할 수 없습니다.
`connectivity_mode` 변수 하나로 아래 3가지 모드를 전환할 수 있게 설계했습니다.

```
"direct_connect" → VGW + Route Propagation만 생성 (VIF는 콘솔에서 수동)
"vpn"            → VGW + CGW + VPN Connection 자동 생성
"peering"        → VPC Peering 생성 (VGW 없음)
```

VPN 모드에서 온프레미스 IP는 `terraform_remote_state`로 도쿄 onpre state에서 자동 조회합니다.

---

### 3-9. CloudTrail + AWS Config (`modules/cloudtrail/`)

**온프레미스 Prometheus/Grafana로 대체할 수 없는 이유**
- CloudTrail: AWS API 호출 이력 — Terraform으로 누가 무슨 리소스를 만들었는지 기록. AWS 외부 도구로 수집 불가.
- AWS Config: 리소스 설정 변경 이력 및 규정 준수 여부 평가. CSAP 인증 항목에서 필수 요구.

**S3 버킷 정책이 필요한 이유**
CloudTrail이 S3에 쓰기 위해서는 S3 버킷 정책에 CloudTrail 서비스 주체(`cloudtrail.amazonaws.com`)의 `s3:PutObject` 허용이 명시적으로 필요합니다.

---

### 3-10. S3 (`modules/s3/`)

**버킷 3개로 분리한 이유**

| 버킷 | 용도 | 분리 이유 |
|---|---|---|
| `2team-hometax-db` | DB 백업 | 접근 권한을 RDS/자동화로만 제한 |
| `2team-hometax-storage` | 정적 파일 (CloudFront Origin) | CloudFront OAC로만 읽기 허용 |
| `2team-hometax-logs` | VPC Flow Log / CloudTrail / WAF 로그 | 로그 전용 격리, 삭제 방지 |

---

## 4. 레이어 구조 (분리 적용)

apply 속도와 관리 편의를 위해 3개 레이어로 분리했습니다.

```
terraform/cloud/
├── 1-network/   # VPC, S3, ECR, Connectivity  (~5분)
├── 2-security/  # WAF, CloudTrail              (~3분)
├── 3-compute/   # EKS, RDS, ALB, CloudFront, Route53  (~20분)
└── modules/     # 공용 모듈 (이동 없음)
```

레이어 간 값은 `terraform_remote_state`로 전달합니다.
```
1-network → (outputs) → 2-security, 3-compute
2-security → (waf_web_acl_arn) → 3-compute
```

---

## 5. 온프레미스 ↔ 클라우드 apply 순서

**Peering 모드** (onpre 먼저 — VPC ID remote state 자동 조회)
```powershell
# 0. 온프레미스 먼저 apply (VPC ID 확정)
cd terraform/onpre
terraform apply -var="management_bootstrap=true"

# 1. 네트워크 레이어 (VPC Peering 요청 생성)
cd ../cloud/1-network
terraform init

# [기존 S3 버킷이 있는 경우만] state에 등록
terraform import "module.s3.aws_s3_bucket.backup" "2team-hometax-db"
terraform import "module.s3.aws_s3_bucket.static" "2team-hometax-storage"
terraform import "module.s3.aws_s3_bucket.logs" "2team-hometax-logs"

terraform apply

# 2. VPC Peering 수락 (cross-region은 자동 수락 불가 — AWS 콘솔 또는 CLI)
# AWS 콘솔: VPC → Peering Connections → 요청 선택 → Actions → Accept Request
# 또는 CLI (PowerShell):
$PEERING_ID = aws ec2 describe-vpc-peering-connections --region ap-northeast-2 `
  --filters "Name=status-code,Values=pending-acceptance" `
  --query "VpcPeeringConnections[0].VpcPeeringConnectionId" --output text

aws ec2 accept-vpc-peering-connection --region ap-northeast-2 --vpc-peering-connection-id $PEERING_ID

# 3. 온프레미스 도쿄 → 서울 라우팅 추가 (remote state에서 Peering ID 자동 조회)
cd ../../onpre
terraform apply -var="management_bootstrap=true"

# 4. 보안 레이어
cd ../cloud/2-security
terraform init && terraform apply

# 5. DMS 중단 (3-compute apply 전 필수 — 엔드포인트/태스크 변경 시 실행 중이면 오류)
aws dms stop-replication-task --replication-task-arn arn:aws:dms:ap-northeast-2:867344474265:task:GL3OQ572R5APZCOIOULWWVNT44 --region ap-northeast-2
# stopped 확인 후 진행
aws dms describe-replication-tasks --filters Name=replication-task-arn,Values=arn:aws:dms:ap-northeast-2:867344474265:task:GL3OQ572R5APZCOIOULWWVNT44 --region ap-northeast-2 --query "ReplicationTasks[0].Status"

# 6. 컴퓨트 레이어
cd ../3-compute
terraform init && terraform apply
# → configmap-failover.yaml 자동 생성 (k8s/prod/configmap-failover.yaml)

# 7. DMS target 엔드포인트 커스텀 시크릿으로 복원 후 재시작
# (RDS 관리 시크릿 rds!db-... 은 DMS 접근 불가 — 커스텀 시크릿 사용)
[System.IO.File]::WriteAllText("modify-endpoint.json", '{"EndpointArn":"arn:aws:dms:ap-northeast-2:867344474265:endpoint:KWZXBMI4Q5D5VE3KFRHKO4P6UI","EngineName":"postgres","EndpointType":"target","DatabaseName":"hometax_db","PostgreSQLSettings":{"SecretsManagerSecretId":"arn:aws:secretsmanager:ap-northeast-2:867344474265:secret:hometax/dms/rds-pg-target-HwhQYy","SecretsManagerAccessRoleArn":"arn:aws:iam::867344474265:role/dms-secrets-manager-role"}}')
aws dms modify-endpoint --cli-input-json file://modify-endpoint.json --region ap-northeast-2

# target 엔드포인트 연결 테스트 → successful 확인 후 재시작
aws dms test-connection --replication-instance-arn arn:aws:dms:ap-northeast-2:867344474265:rep:GHJIOJTLZZAMBA52A77LEAC5WI --endpoint-arn arn:aws:dms:ap-northeast-2:867344474265:endpoint:KWZXBMI4Q5D5VE3KFRHKO4P6UI --region ap-northeast-2
aws dms describe-connections --filters Name=endpoint-arn,Values=arn:aws:dms:ap-northeast-2:867344474265:endpoint:KWZXBMI4Q5D5VE3KFRHKO4P6UI --region ap-northeast-2 --query "Connections[0].Status"

aws dms start-replication-task --replication-task-arn arn:aws:dms:ap-northeast-2:867344474265:task:GL3OQ572R5APZCOIOULWWVNT44 --start-replication-task-type resume-processing --region ap-northeast-2

# 8. ansible/group_vars/all.yml 자동 업데이트
cd <repo-root>
bash scripts/setup-vars.sh
# rds_endpoint, rds_password, ecr_frontend_url, ecr_backend_url,
# harbor_ecr_access_key, harbor_ecr_secret_key 자동 주입

# 9. automation EC2에서 kubeconfig 등록 확인
#    - /usr/local/bin/eks-kubeconfig-sync.sh 크론(5분 간격)으로 자동 등록
#    - cloud를 onpre보다 나중에 apply해도 최대 5분 내 자동 등록
k-cloud get nodes
```

**VPN / Direct Connect 모드** (cloud 먼저)
```powershell
cd terraform/cloud/1-network && terraform init && terraform apply
cd ../2-security              && terraform init && terraform apply
cd ../3-compute               && terraform init && terraform apply
# → 3-compute apply 후 scripts/setup-vars.sh 실행 (위 8번 단계 참고)

cd ../../onpre
terraform apply -var="eks_cluster_name=$(cd ../cloud/3-compute && terraform output -raw eks_cluster_name)"
```

automation EC2가 부팅되면 userdata에서 자동으로 `aws eks update-kubeconfig`를 실행합니다.

> **all.yml 자동 업데이트 방식**
> `3-compute apply` 완료 후 `bash scripts/setup-vars.sh`를 1회 실행하면
> `rds_endpoint`, `rds_password`, `ecr_frontend_url`, `ecr_backend_url`,
> `harbor_ecr_access_key`, `harbor_ecr_secret_key` 가 `ansible/group_vars/all.yml`에 자동 주입됩니다.
> 스크립트는 1-network / 3-compute terraform output과 AWS Secrets Manager를 참조합니다.

---

## 5-1. 3-compute 재구성 시 apply 순서 (클러스터 신규/재구성)

`data "aws_lb" "ingress_nginx"` 가 nginx NLB를 조회하므로, **nginx가 없는 상태에서 전체 apply를 하면 data source 오류로 실패합니다.**
아래 3단계로 진행해야 합니다.

```powershell
# Step 1: nginx NLB 제외하고 먼저 apply (EKS/RDS/ALB/DMS + AWS LBC IAM만 생성)
cd terraform/cloud/3-compute
terraform apply -target=module.eks -target=module.rds -target=module.alb -target=module.dms -target=aws_ssm_parameter.onprem_db_password

# Step 2: automation-01에서 AWS LBC 설치 후 nginx ingress 설치
#   (EKS private endpoint이므로 반드시 automation-01 또는 VPC 내부 호스트에서 실행)
helm upgrade --install aws-load-balancer-controller eks/aws-load-balancer-controller \
  -n kube-system --kube-context cloud-cluster \
  --set clusterName=hometax-eks-prod \
  --set serviceAccount.create=true \
  --set serviceAccount.name=aws-load-balancer-controller

./k8s/scripts/setup-nginx-ingress.sh
# → nginx NLB가 생성되고 hometax-nginx-nlb-sg SG가 연결됨

# Step 3: 전체 apply (CloudFront VPC Origin이 nginx NLB ARN으로 자동 생성)
terraform apply
```

**왜 AWS LBC가 필요한가?**
Kubernetes in-tree NLB 프로비저너는 NLB 생성 시 SG를 연결하지 않으며, 생성 후 추가도 불가합니다.
CloudFront VPC Origin은 SG가 있는 NLB만 지원하므로 AWS Load Balancer Controller가 필수입니다.

**nginx NLB SG (`hometax-nginx-nlb-sg`) 인바운드 규칙**
CloudFront origin-facing prefix list(`com.amazonaws.global.cloudfront.origin-facing`)는 45개 엔트리로 구성되어 있으며,
port 2개(80, 443)와 곱하면 90개 규칙 → AWS SG 기본 한도(60) 초과.
내부 NLB는 VPC가 보안 경계이므로 `0.0.0.0/0` 허용으로 처리합니다.

---

## 5-2. apply 시 알려진 문제 및 해결

### Route53 weighted 레코드 충돌
`core-flow.site` 단순 A 레코드가 존재하는 경우 weighted 레코드 생성 시 오류 발생.
apply 전 기존 단순 레코드를 삭제해야 합니다:
```powershell
[System.IO.File]::WriteAllText("delete-record.json", '{"Changes":[{"Action":"DELETE","ResourceRecordSet":{"Name":"core-flow.site.","Type":"A","TTL":300,"ResourceRecords":[{"Value":"13.192.125.221"}]}}]}')
aws route53 change-resource-record-sets --hosted-zone-id Z09821662227RFW2W1C9L --region ap-northeast-2 --change-batch file://delete-record.json
```

### Karpenter Pod Identity 409 충돌
state에서 제거됐으나 AWS에 존재하는 경우 — import 후 apply:
```powershell
terraform import "module.eks.module.karpenter.aws_eks_pod_identity_association.karpenter[0]" hometax-eks-prod,a-myyo9awn8mujp8ndn
```

### DMS SG — Secrets Manager VPC 엔드포인트 접근
DMS → Secrets Manager 연결 타임아웃 시 두 가지 SG 규칙 확인:
1. DMS SG(`sg-0cc2f2301ba51570b`) egress 443 → 0.0.0.0/0 허용
2. RDS SG(`sg-0b7828a5f2c1d1a6f`, Secrets Manager VPC 엔드포인트 SG) ingress 443 ← DMS SG 허용

```powershell
# DMS SG egress 443 추가
[System.IO.File]::WriteAllText("sg-egress.json", '[{"IpProtocol":"tcp","FromPort":443,"ToPort":443,"IpRanges":[{"CidrIp":"0.0.0.0/0","Description":"Secrets Manager HTTPS"}]}]')
aws ec2 authorize-security-group-egress --group-id sg-0cc2f2301ba51570b --ip-permissions file://sg-egress.json --region ap-northeast-2

# RDS SG ingress 443 추가
[System.IO.File]::WriteAllText("rds-ingress.json", '[{"IpProtocol":"tcp","FromPort":443,"ToPort":443,"UserIdGroupPairs":[{"GroupId":"sg-0cc2f2301ba51570b","Description":"DMS to Secrets Manager VPC endpoint"}]}]')
aws ec2 authorize-security-group-ingress --group-id sg-0b7828a5f2c1d1a6f --ip-permissions file://rds-ingress.json --region ap-northeast-2
```

### state drift — InvalidPermission.NotFound
SG 규칙이 state와 실제 AWS 간 불일치 시:
```powershell
terraform apply -refresh-only
# yes 입력 후 다시 terraform apply
```

### VPC 피어링 경로 누락 (kubectl hang)
onpre apply 후 management RT에 172.20.0.0/16 경로가 없으면 kubectl hang:
```powershell
cd terraform/onpre
terraform apply -target="aws_route.peering_to_seoul_management[0]" -var="management_bootstrap=true"
```

---

## 6. kubectl 컨텍스트 전환

automation EC2에는 온프레미스 K8s와 서울 EKS 두 개의 컨텍스트가 등록됩니다.
`k-cloud` / `k-onpre`는 `~/.bashrc`에 등록된 **bash function**입니다 (alias 아님 — 하이픈 함수명은 `function` 키워드 필수).

```bash
# 컨텍스트 목록 확인
k-ctx

# 클라우드 EKS로 전환 (컨텍스트 전환만)
k-cloud

# 클라우드 EKS로 전환 + kubectl 명령 실행
k-cloud get nodes
k-cloud get pods -n prod

# 온프레미스 K8s로 전환
k-onpre
k-onpre get nodes
```

> ⚠️ EKS Private Endpoint(`172.20.x.x`)는 VPC Peering 경유로만 접근 가능합니다.
> onpre `terraform apply` 로 management/private RT에 `172.20.0.0/16 → pcx-xxx` 경로가 등록되어야 합니다.
> 경로 미등록 시 kubectl이 hang됩니다 — `nc -zv -w 5 <EKS_ENDPOINT_IP> 443` 으로 연결 확인.

> ⚠️ destroy → apply 후 EKS 엔드포인트가 바뀌면 kubeconfig를 재등록해야 합니다.
> eks-kubeconfig-sync 크론이 5분 내 자동 등록하지만, 즉시 필요하면 수동으로:
> ```bash
> aws eks update-kubeconfig --name hometax-eks-prod --region ap-northeast-2 --alias cloud-cluster
> ```

---

## 7. Destroy 절차

레이어 분리 이후 destroy는 **역순(3 → 2 → 1)** 으로 진행합니다.

### 사전 작업

#### S3 버킷을 남겨두는 경우 — 1-network state에서 제외
```powershell
cd terraform/cloud/1-network
terraform state list | grep s3

terraform state rm "module.s3.aws_s3_bucket.backup"
terraform state rm "module.s3.aws_s3_bucket.static"
terraform state rm "module.s3.aws_s3_bucket.logs"
```

#### S3 버킷을 삭제하는 경우 — 객체 먼저 비우기
```powershell
$BUCKET = "2team-hometax-logs"   # 버킷별 반복

aws s3api delete-objects --bucket $BUCKET `
  --delete (aws s3api list-object-versions --bucket $BUCKET `
    --query '{Objects: Versions[].{Key:Key,VersionId:VersionId}}' --output json)

aws s3api delete-objects --bucket $BUCKET `
  --delete (aws s3api list-object-versions --bucket $BUCKET `
    --query '{Objects: DeleteMarkers[].{Key:Key,VersionId:VersionId}}' --output json)
```

### destroy 실행 (역순)
```powershell
cd terraform/cloud/3-compute && terraform destroy
cd ../2-security              && terraform destroy
cd ../1-network               && terraform destroy
```

### 완료 확인
```powershell
# 각 레이어별 state 비어있는지 확인
terraform -chdir=terraform/cloud/3-compute state list
terraform -chdir=terraform/cloud/2-security state list
terraform -chdir=terraform/cloud/1-network  state list

# AWS 리소스 잔존 여부
aws rds describe-db-instances --region ap-northeast-2 --query 'DBInstances[*].DBInstanceIdentifier'
aws eks list-clusters --region ap-northeast-2
aws s3 ls | grep 2team-hometax
```

---

## 8. 파일 구조

```
terraform/cloud/
├── 1-network/            # 레이어 1 — VPC, S3, ECR, Connectivity
│   ├── main.tf
│   ├── variables.tf
│   ├── outputs.tf        # vpc_id, subnet IDs, s3 ARN 등 → 하위 레이어로 전달
│   ├── backend.tf        # state: cloud/network/terraform.tfstate
│   └── terraform.tfvars
│
├── 2-security/           # 레이어 2 — WAF, CloudTrail
│   ├── main.tf           # 1-network remote state 참조
│   ├── variables.tf
│   ├── outputs.tf        # waf_web_acl_arn → 3-compute로 전달
│   ├── backend.tf        # state: cloud/security/terraform.tfstate
│   └── terraform.tfvars
│
├── 3-compute/            # 레이어 3 — EKS, RDS, ALB, CloudFront, Route53
│   ├── main.tf           # 1-network, 2-security remote state 참조
│   ├── variables.tf
│   ├── outputs.tf        # eks_cluster_name, cloudfront_domain 등
│   ├── backend.tf        # state: cloud/compute/terraform.tfstate
│   └── terraform.tfvars
│
├── modules/              # 공용 모듈 (각 레이어에서 ../modules/ 로 참조)
│   ├── vpc/              # VPC / 서브넷 / NAT / Flow Log
│   ├── s3/               # S3 버킷 3개
│   ├── ecr/              # ECR 레포 2개
│   ├── waf/              # WAFv2 (us-east-1 provider)
│   ├── cloudfront/       # CloudFront + VPC Origin
│   ├── alb/              # Internal ALB
│   ├── eks/              # EKS + Karpenter IAM
│   ├── rds/              # RDS PostgreSQL 14
│   ├── dms/              # DMS — 온프레미스 PostgreSQL → RDS CDC 실시간 복제
│   ├── route53/          # Weighted + Failover (온프레미스 70 / 클라우드 30)
│   ├── cloudtrail/       # CloudTrail + AWS Config
│   └── connectivity/     # VGW / VPN / Peering 분기
│
├── PLAN.md               # 구현 계획 + 예상 비용
└── README.md             # 본 문서
```

---

## 9. 테스트 환경 vs 운영 환경 차이

| 항목 | 테스트 (현재) | 운영 권장 |
|---|---|---|
| NAT Gateway | 1개 (단일화) | 3개 (AZ별) |
| EKS 노드 | t3.xlarge × 2 | m5.xlarge × 2 이상 |
| RDS | db.t3.medium | db.r6g.xlarge |
| 연결 방식 | vpn 또는 peering | direct_connect |
| 월 비용 | ≈ $589 | ≈ $1,119 |

---

## 10. 운영 전환 시 필수 설정 변경 사항

### ⚠️ RDS 삭제 보호 (`modules/rds/main.tf`)

테스트 환경에서는 `terraform destroy`가 편하도록 삭제 보호를 해제해 두었습니다.
**운영 환경 전환 전 반드시 아래 값으로 변경해야 합니다.**

```hcl
# 현재 (테스트)
deletion_protection = false
skip_final_snapshot = true

# 운영 환경으로 변경
deletion_protection       = true   # AWS 콘솔에서도 삭제 불가
skip_final_snapshot       = false  # 삭제 전 최종 스냅샷 자동 생성
final_snapshot_identifier = "seoul-dr-replica-final"
```

| 설정 | 역할 |
|---|---|
| `deletion_protection = true` | RDS를 AWS 콘솔 / Terraform 어디서도 실수로 삭제 못하게 보호 |
| `skip_final_snapshot = false` | 삭제 시 자동으로 스냅샷 생성 → 데이터 복구 가능 |

### ⚠️ S3 강제 삭제 (`modules/s3/main.tf`)

현재 `force_destroy = false`로 설정되어 있어 버킷에 파일이 있으면 삭제 불가입니다.
운영 환경에서는 이 값을 **절대 `true`로 변경하지 마세요** (로그/백업 데이터 전체 삭제 위험).

### 전체 운영 전환 체크리스트

- [ ] `modules/rds/main.tf` — `deletion_protection = true`
- [ ] `modules/rds/main.tf` — `skip_final_snapshot = false`, `final_snapshot_identifier` 지정
- [ ] `modules/vpc/main.tf` — `single_nat_gateway = false` (NAT GW 3개로 복원)
- [ ] `modules/eks/main.tf` — `instance_types = ["m5.xlarge"]`
- [ ] `modules/rds/main.tf` — `instance_class = "db.r6g.xlarge"`
- [ ] `terraform.tfvars` — `connectivity_mode = "direct_connect"`

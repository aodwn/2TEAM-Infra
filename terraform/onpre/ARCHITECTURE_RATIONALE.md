# Hybrid Cloud DR – Bare-Metal PoC (B2G) 코드 실행 이유 정리

> **프로젝트 개요**  
> AWS 위에 온프레미스 환경을 시뮬레이션하여 하이브리드 클라우드 DR(Disaster Recovery) PoC를 구성하는 Terraform 코드입니다.  
> 총 10개 EC2 노드를 6계층 네트워크 분리 아키텍처로 배포합니다.

---

## 목차

1. [main.tf](#1-maintf)
2. [variables.tf](#2-variablestf)
3. [vpc.tf](#3-vpctf)
4. [subnets.tf](#4-subnetstf)
5. [security_groups.tf](#5-security_groupstf)
6. [instances.tf](#6-instancestf)
7. [outputs.tf](#7-outputstf)

---

## 1. main.tf

**역할: Terraform 엔진 및 Provider 초기화**

| 구성 요소 | 실행 이유 |
|---|---|
| `required_version >= 1.5.0` | 1.5 이상에서 추가된 `import`, `check` 블록 등 최신 기능 보장 |
| `required_providers aws ~> 5.0` | AWS Provider v5의 신규 리소스(`aws_eip.domain`) 사용 필요 |
| `required_providers local ~> 2.0` | `local_file` 리소스로 Ansible `hosts.ini` 자동 생성 지원 |
| `backend "s3"` (주석 처리) | 팀/프로덕션 전환 시 원격 상태 저장소로 즉시 활성화 가능하도록 준비 |
| `provider "aws" { region }` | 서울 리전(`ap-northeast-2`)에 리소스 배포 |
| `default_tags (locals.common_tags)` | 모든 리소스에 Project / Environment / ManagedBy / Owner 태그를 자동 적용하여 비용 추적 및 관리 일원화 |

---

## 2. variables.tf

**역할: 하드코딩 제거 – 모든 값을 변수로 중앙 관리**

| 변수 그룹 | 실행 이유 |
|---|---|
| `project`, `environment` | 태그를 통한 리소스 식별 및 비용 분류 |
| `aws_region`, `az_primary`, `az_secondary` | 멀티 AZ HA 구성을 위해 AZ를 명시적으로 분리 (`ap-northeast-2a` / `2c`) |
| VPC/서브넷 CIDR 변수들 | security_groups.tf에서 CIDR 목록을 locals로 재사용하기 위한 단일 출처(Single Source of Truth) |
| `admin_ssh_cidrs` | 관리자 IP를 변수로 격리하여 실수로 `0.0.0.0/0` SSH가 열리지 않도록 강제 |
| 인스턴스 타입 변수들 | PoC → 운영 전환 시 인스턴스 사이즈만 변경하면 되도록 분리 |
| `ami_id` | Ubuntu 22.04 LTS를 명시 – 재현 가능한 배포 보장 |
| `db_data_volume_size`, `storage_nfs_volume_size` 등 | 데이터 볼륨 크기를 루트 볼륨과 분리하여 독립적으로 조정 가능 |
| `management_bootstrap` | Management Zone NAT 경로를 조건부로 제어하는 플래그 (기본값 `false`) |

### management_bootstrap 변수 상세

온프레미스 시뮬레이션과 초기 패키지 설치 사이의 모순을 해결하는 2단계 워크플로우를 지원합니다.

```
1단계: terraform apply -var="management_bootstrap=true"
  └── management RT에 NAT 경로 추가
  └── userdata_management 실행 (Ansible, Docker, kubectl 등 설치 완료)

2단계: terraform apply  (기본값 false)
  └── NAT 경로 제거 → 격리 환경 완성 (온프레미스 시뮬레이션)
```

> 라우트 테이블만 변경되므로 인스턴스와 EBS 데이터는 영향 없음.  
> 데모 시연 시 이미지 pull이 필요한 경우에도 동일하게 NAT를 임시 개방 후 닫는 방식으로 활용.

---

## 3. vpc.tf

**역할: VPC 기반 네트워크 인프라 구성**

### aws_vpc.main
- **이유**: AWS에서 온프레미스 환경을 시뮬레이션하는 격리된 가상 네트워크 생성
- `enable_dns_support` / `enable_dns_hostnames = true` → EC2 인스턴스 간 DNS 이름 해석 활성화

### aws_vpc_ipv4_cidr_block_association.secondary
- **이유**: 향후 OpenStack 컨트롤 플레인 영역(`10.10.0.0/16`)을 위한 별도 CIDR 확보
- 기본 VPC CIDR(`10.0.0.0/16`)와 주소 공간 충돌 없이 확장 가능

### aws_internet_gateway.igw
- **이유**: Public 서브넷(Bastion, Proxy)에서 인터넷 인바운드/아웃바운드 트래픽 처리

### aws_eip.nat
- **이유**: NAT Gateway에 고정 공인 IP 부여 → Private 서브넷의 아웃바운드 트래픽 출구 역할

### aws_eip.bastion
- **이유**: Bastion 호스트에 안정적인 공인 IP 부여 → 관리자 SSH 엔드포인트 고정

### aws_eip.proxy_vip
- **이유**: Keepalived VIP(Virtual IP) 시뮬레이션  
  - 실제 온프레미스에서는 VRRP/Gratuitous ARP로 VIP가 노드 간 이동하지만, AWS는 이를 지원하지 않음
  - EIP를 `proxy[0]`에 연결하고 장애 훈련 시 `proxy[1]`으로 수동 재연결하여 VIP 페일오버 시뮬레이션

### aws_nat_gateway.nat
- **이유**: Private 서브넷의 인스턴스가 패키지 업데이트, 컨테이너 이미지 풀 등 아웃바운드 인터넷 접근 가능하도록 함
- Proxy 서브넷(`proxy_a`)에 배치하여 공인 IP 자원 효율화

---

## 4. subnets.tf

**역할: 6계층 네트워크 분리 아키텍처 구현**

### 계층별 서브넷 구성 이유

| 계층 | 서브넷 | 이유 |
|---|---|---|
| **L1 Public** | `bastion_a` (10.0.2.0/24) | 관리자 SSH 진입점을 DMZ와 분리. 단일 진입 통제 |
| **L1 Public** | `proxy_a` (10.0.1.0/24, AZ-a) | HAProxy 주(Primary) 노드. NAT GW도 이 서브넷에 배치 |
| **L1 Public** | `proxy_c` (10.0.3.0/24, AZ-c) | HAProxy HA 노드. 다른 AZ에 배치하여 AZ 장애 대비 |
| **L2 Private** | `app_a/c` (10.0.10-11.0/24) | K8s Worker 노드. 인터넷 직접 노출 없이 NAT 경유 아웃바운드만 허용 |
| **L3 Private** | `db_a/c` (10.0.20-21.0/24) | PostgreSQL Active/Standby. DB는 앱 티어에서만 접근 가능 |
| **L4 Private** | `storage_a` (10.0.40.0/24) | NFS 서버. 앱/DB 티어만 마운트 가능 |
| **L6 Management** | `management_a` (10.0.50.0/24) | **조건부 격리**: `management_bootstrap` 변수로 NAT 경로 제어 |
| **Future** | `control_plane_a` (10.10.0.0/24) | OpenStack 컨트롤러 예약 공간 (현재 인스턴스 없음) |

### 라우트 테이블 구성 이유

| 라우트 테이블 | 대상 | 이유 |
|---|---|---|
| `public` (→ IGW) | bastion, proxy | 인터넷 인바운드/아웃바운드 필요 |
| `private` (→ NAT GW) | app, db, storage, control_plane | 아웃바운드만 허용, 인바운드 차단 |
| `management` (조건부 NAT) | management_a | `management_bootstrap=true` 시 NAT 경로 추가, `false`(기본값) 시 완전 격리 |

### management 라우트 테이블 – dynamic 블록 사용 이유

```hcl
dynamic "route" {
  for_each = var.management_bootstrap ? [1] : []
  content {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.nat.id
  }
}
```

- 단일 `terraform apply` 커맨드로 NAT 경로를 추가/제거할 수 있어 인스턴스 재생성 없이 격리 상태 전환 가능
- 인스턴스와 EBS 데이터에 영향 없이 라우트 테이블 항목만 변경됨

> **Management Zone 격리 이유**: 모니터링/자동화 서버에서 데이터 유출(exfiltration) 방지. SG 규칙만으로는 부족하므로 라우팅 레벨에서도 이중 차단.

---

## 5. security_groups.tf

**역할: 최소 권한(Least-Privilege) / Zero-Trust 티어 간 접근 제어**

> **주의**: AWS SG description 필드는 영문·숫자·일부 특수문자만 허용 (`^[0-9A-Za-z_ .:/()#,@\[\]+=&;{}!$*-]*$`).  
> 한글 포함 시 `terraform plan` 단계에서 오류 발생 → 모든 description은 영문으로 작성.

### locals (proxy_cidrs, app_cidrs, db_cidrs)
- **이유**: 동일 CIDR 목록이 여러 SG 규칙에 반복되는 것을 방지. 변수 변경 시 한 곳만 수정

### SG 1 – Bastion
- **이유**: 인터넷에서 SSH(`22`)를 받는 유일한 진입점. 관리자 CIDR(`admin_ssh_cidrs`)로만 제한
- 아웃바운드: VPC 내 전체에 SSH 가능 (점프 호스트 역할)
- Grafana(3000), Prometheus(9090) 아웃바운드: 관리 영역 UI를 SSH 포트 포워딩으로만 접근 가능하도록

### SG 2 – Proxy
- **이유**: 인터넷 HTTP(80)/HTTPS(443) 수신 + 앱 티어로 포워딩하는 DMZ 역할
- SSH는 Bastion SG에서만 허용
- Proxy → App 포워딩 규칙은 별도 `aws_security_group_rule`로 분리 (순환 참조 방지)

### SG 3 – App (K8s Workers)
- **이유**: Proxy에서만 트래픽 수신. DB/Storage 접근은 아웃바운드로만 허용
- SSH: Bastion SG + Automation SG (Ansible/Kubespray 프로비저닝)
- 메트릭 스크랩: Monitoring SG (Prometheus node-exporter 9100)

### SG 4 – DB (PostgreSQL HA)
- **이유**: App SG에서만 PostgreSQL(5432) 수신. 인트라 티어 스트리밍 복제도 허용
- `postgres_exporter(9187)` 스크랩을 Monitoring SG에서만 허용

### SG 5 – Storage (NFS)
- **이유**: App SG, DB SG에서만 NFS(2049) 수신. 다른 접근 경로 완전 차단

### SG 6a – Monitoring (Prometheus/Grafana)
- **이유**: Management Zone에서 모든 티어의 메트릭을 스크랩하는 단방향 아웃바운드 규칙
- UI 접근은 Bastion SSH 터널을 통해서만 허용 (공인 IP 없음)

### SG 6b – Automation (Ansible/Kubespray)
- **이유**: App, Proxy, DB, Storage 티어에 SSH 프로비저닝 아웃바운드만 허용
- 인바운드는 Bastion SG에서만 허용

### aws_security_group_rule (독립 리소스)
- **이유**: Proxy ↔ App, App ↔ DB, App ↔ Storage, DB ↔ Storage 간 규칙은 **순환 참조(Circular Dependency)** 발생
  - Terraform은 플랜 타임에 SG 간 순환 의존성을 해결할 수 없음
  - 인라인 블록 대신 독립 `aws_security_group_rule`로 분리하면 모든 SG 생성 후 규칙이 적용되어 순환 문제 해소

---

## 6. instances.tf

**역할: 10개 EC2 노드 정의 + Ansible 인벤토리 자동 생성**

### userdata_base (공통 초기화 – bastion, proxy, app, db, storage)

| 작업 | 이유 |
|---|---|
| `apt-get upgrade -y` | 최신 보안 패치 자동 적용 |
| `timedatectl set-timezone Asia/Seoul` | 전체 노드 로그 타임스탬프 통일 (KST) |
| `amazon-ssm-agent` 설치 | SSH 포트 개방 없이 SSM Session Manager 폴백 접근 보장 |
| `curl, wget, jq` 등 설치 | 이후 Ansible 플레이북 실행에 필요한 공통 유틸리티 |

### userdata_management (관리 영역 전용 – monitoring, automation)

`userdata_base`의 모든 내용 포함 + 아래 추가 패키지 설치.  
**반드시 `management_bootstrap=true` (NAT 있음) 상태에서 인스턴스를 생성해야 설치 완료.**  
이후 격리 전환(`management_bootstrap=false`) 시에도 EBS에 설치 내용이 유지됨.

| 패키지 | 이유 |
|---|---|
| `ansible`, `netaddr`, `jinja2`, `ruamel.yaml` | Ansible 실행 + Kubespray 의존성 |
| `python3`, `python3-pip`, `python3-venv` | Ansible 및 관련 도구 실행 환경 |
| `docker-ce`, `containerd.io` | 컨테이너 이미지 관리 (데모 시 NAT 열어 pull) |
| `kubectl` | K8s 클러스터 관리 CLI |
| `helm` | K8s 패키지(차트) 관리 |
| `git` | Kubespray, Ansible 롤 클론 |

### Bastion Host (1대)
- **이유**: 단일 SSH 진입점. EIP 고정 → 관리자 접속 주소 불변
- `associate_public_ip_address = false` → 자동 공인 IP 방지, EIP만 사용

### Proxy / HAProxy (2대, AZ-a & AZ-c)
- **이유**: HAProxy + Keepalived HA 구성 시뮬레이션. 다른 AZ에 배치하여 단일 AZ 장애 대비
- `proxy[0]`에 `proxy_vip` EIP 연결 → 장애 훈련 시 `proxy[1]`으로 재연결하여 VIP 이동 시뮬레이션

### App / K8s Workers (2대, AZ-a & AZ-c)
- **이유**: Java Spring Boot 파드를 K8s로 운영. 멀티 AZ HA
- `t3.xlarge` (4vCPU/16GB) → K8s + 컨테이너 런타임 운영에 충분한 사양

### DB / PostgreSQL HA (2대, AZ-a Active & AZ-c Standby)
- **이유**: PostgreSQL Streaming Replication으로 Active-Standby 구성
- 별도 EBS 데이터 볼륨(`/dev/sdb`, `delete_on_termination = false`) → 인스턴스 종료 후에도 데이터 보존

### Storage / NFS (1대)
- **이유**: SAN/NAS 공유 스토리지 시뮬레이션. App, DB 티어에서 NFS 마운트
- 별도 NFS 익스포트 볼륨(`100GiB`) → 루트 볼륨과 데이터 분리

### Monitoring / Prometheus + Grafana (1대, Management Zone)
- **이유**: 전체 9개 노드 메트릭 수집 및 시각화
- `associate_public_ip_address = false` → 공인 IP 없음, Bastion 터널로만 UI 접근
- 별도 TSDB 볼륨(`50GiB`, `delete_on_termination = false`) → Prometheus 시계열 데이터 보존
- `userdata_management` 적용 → Ansible, Docker, kubectl 등 관리 도구 사전 설치

### Automation / Ansible + Kubespray (1대, Management Zone)
- **이유**: K8s 클러스터 구축(Kubespray) 및 전체 인프라 구성(Ansible) 자동화 제어 노드
- 별도 데이터 볼륨(`50GiB`) → Ansible roles, Kubespray 저장소, 프로비저닝 아티팩트 영구 보관
- `userdata_management` 적용 → Ansible, Docker, kubectl 등 관리 도구 사전 설치

### SSH 키 배포 (SCP 방식)

공개키는 `key_name = var.key_pair_name`으로 모든 인스턴스에 자동 배포됨.  
개인키는 automation-01에만 수동으로 SCP 복사 (로컬 터미널에서 실행):

```bash
BASTION_IP=$(terraform output -raw bastion_public_ip)
AUTOMATION_IP=$(terraform output -raw automation_private_ip)

# bastion 경유하여 automation-01에 개인키 복사
scp -i hybrid-cloud-dr-key.pem \
    -o ProxyJump=ubuntu@${BASTION_IP} \
    hybrid-cloud-dr-key.pem \
    ubuntu@${AUTOMATION_IP}:~/.ssh/id_rsa

# 키 권한 설정
ssh -i hybrid-cloud-dr-key.pem \
    -J ubuntu@${BASTION_IP} \
    ubuntu@${AUTOMATION_IP} \
    "chmod 600 ~/.ssh/id_rsa"
```

### local_file.ansible_inventory (Ansible 인벤토리 자동 생성)

- **이유**: `terraform apply` 이후 인스턴스 IP를 수동으로 `hosts.ini`에 옮겨 적는 실수 방지
- 실제 할당된 `private_ip`를 직접 참조하여 `ansible/inventory/hosts.ini`를 덮어씀
- 재배포 시에도 항상 최신 IP로 자동 갱신

```
terraform apply 완료
  → aws_instance.*.private_ip 확정
  → ansible/inventory/hosts.ini 자동 생성
```

---

## 7. outputs.tf

**역할: 배포 후 운영에 필요한 리소스 정보 노출**

| Output | 이유 |
|---|---|
| `vpc_id`, `subnet_ids`, `route_table_ids` | 다운스트림 Terraform 모듈 또는 Ansible 인벤토리에서 참조 |
| `security_group_ids` | 추가 리소스 연결 또는 감사(Audit) 시 SG ID 확인 |
| `bastion_public_ip` | 관리자가 즉시 SSH 접속 가능한 주소 출력 |
| `proxy_vip_public_ip` | 애플리케이션 인바운드 엔드포인트 (HAProxy VIP) |
| `nat_eip_public_ip` | 방화벽 화이트리스트 등록을 위한 NAT 아웃바운드 IP |
| `db_private_ips`, `app_private_ips` | Ansible 인벤토리 자동 생성 시 참조 (local_file 리소스) |
| `automation_private_ip` | SCP 키 복사 시 대상 주소로 사용 |
| `ssh_connection_guide` | 운영자가 바로 복사해서 사용할 수 있는 SSH 접속 명령어 모음 |
| `grafana` (포트 포워딩 명령) | Management Zone 격리 환경에서 Grafana UI 접근 방법 안내 |

---

## 아키텍처 핵심 설계 원칙 요약

| 원칙 | 구현 방식 |
|---|---|
| **최소 권한 (Least Privilege)** | 각 SG는 필요한 포트/출처만 허용. 기본 차단 |
| **심층 방어 (Defence in Depth)** | 라우트 테이블 + SG 이중 차단 (Management Zone) |
| **단일 진입점** | Bastion이 유일한 SSH 진입점. 모든 내부 노드는 Bastion SG 참조로만 SSH 허용 |
| **HA 구성** | Proxy, App, DB 모두 2개 AZ에 분산 배치 |
| **데이터 내구성** | DB, Storage, Monitoring, Automation의 데이터 볼륨은 `delete_on_termination = false` |
| **재현 가능성** | 모든 값을 variables.tf로 분리. tfvars 파일로 환경별 오버라이드 가능 |
| **순환 의존성 해소** | 티어 간 양방향 SG 참조는 독립 `aws_security_group_rule`로 분리 |
| **격리/부트스트랩 분리** | `management_bootstrap` 변수로 Management Zone NAT를 조건부 제어. 인스턴스 재생성 없이 격리 전환 가능 |
| **인벤토리 자동화** | `local_file` 리소스로 `hosts.ini`를 실제 IP 기준으로 자동 생성. 수동 관리 오류 제거 |

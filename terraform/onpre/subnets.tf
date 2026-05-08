# ==============================================================================
# subnets.tf
# Project  : Hybrid Cloud DR - Bare-Metal PoC (B2G)
# Purpose  : 6계층 네트워크 분리 아키텍처를 구현하는
#            서브넷 정의 및 라우트 테이블.
#
# ┌─────────────────────────────────────────────────────────────────────────┐
# │  네트워크 토폴로지 (6계층 분리)                                          │
# ├──────────┬───────────────────────────────┬──────────────────────────────┤
# │  계층    │  서브넷 / CIDR                │  라우팅 / 비고               │
# ├──────────┼───────────────────────────────┼──────────────────────────────┤
# │  L1 공개 │  Bastion   10.0.2.0/24 AZ-a  │  → IGW (관리자 접속)         │
# │  L1 공개 │  Proxy-A   10.0.1.0/24 AZ-a  │  → IGW (HAProxy DMZ)         │
# │  L1 공개 │  Proxy-C   10.0.3.0/24 AZ-c  │  → IGW (HAProxy HA 노드)     │
# ├──────────┼───────────────────────────────┼──────────────────────────────┤
# │  L2 사설 │  App-A     10.0.10.0/24 AZ-a │  → NAT (K8s 워커)            │
# │  L2 사설 │  App-C     10.0.11.0/24 AZ-c │  → NAT (K8s 워커 HA)         │
# │  L3 사설 │  DB-A      10.0.20.0/24 AZ-a │  → NAT (PostgreSQL 액티브)   │
# │  L3 사설 │  DB-C      10.0.21.0/24 AZ-c │  → NAT (PostgreSQL 스탠바이) │
# │  L4 사설 │  Storage   10.0.40.0/24 AZ-a │  → NAT (NFS 서버)            │
# ├──────────┼───────────────────────────────┼──────────────────────────────┤
# │  L6 관리 │  Mgmt      10.0.50.0/24 AZ-a │  → NAT (모니터링 + 자동화)   │
# ├──────────┼───────────────────────────────┼──────────────────────────────┤
# │  미래    │  CtrlPlane 10.10.0.0/24 AZ-a │  → NAT (OpenStack 예약)      │
# └──────────┴───────────────────────────────┴──────────────────────────────┘
#
# 관리 영역 격리 참고:
#   management_a 서브넷은 의도적으로 암묵적인 VPC 내부 경로
#   (10.0.0.0/16 local)만 포함하는 전용 라우트 테이블
#   (aws_route_table.management)에 연결됩니다.
#   IGW 또는 NAT 게이트웨이를 가리키는 0.0.0.0/0 항목이 없어 다음을 강제합니다:
#     - 모니터링/자동화 노드의 아웃바운드 인터넷 접속 불가
#     - 관리 플레인으로의 인바운드 인터넷 경로 없음
#     - 모든 계층 간 통신은 보안 그룹 규칙을 통과해야 함
# ==============================================================================


# ==============================================================================
# 레이어 1 – 퍼블릭 서브넷 (인터넷 게이트웨이)
# ==============================================================================

# --- 배스천 서브넷 (AZ-a) ---
# 관리자 점프 호스트 진입점. 인터넷에서 SSH가 허용되는 유일한 서브넷
# (배스천 SG → 특정 관리자 CIDR을 통해).
resource "aws_subnet" "bastion_a" {
  vpc_id                  = aws_vpc.main.id
  cidr_block              = var.bastion_subnet_cidr
  availability_zone       = var.az_primary
  map_public_ip_on_launch = false # 배스천 인스턴스에 명시적 EIP 할당

  tags = {
    Name  = "${var.project}-subnet-bastion-a"
    Tier  = "Public"
    Layer = "L1-Public"
    Role  = "Bastion-Admin"
  }
}

# --- 프록시 서브넷 (AZ-a) – HAProxy 기본 노드 ---
# 인터넷 facing 리버스 프록시용 DMZ 서브넷. NAT 게이트웨이도 여기에 배치되어
# 모든 프라이빗 서브넷의 아웃바운드 인터넷 접속을 제공합니다.
resource "aws_subnet" "proxy_a" {
  vpc_id                  = aws_vpc.main.id
  cidr_block              = var.proxy_a_subnet_cidr
  availability_zone       = var.az_primary
  map_public_ip_on_launch = false # VIP 시뮬레이션을 위한 EIP 연결

  tags = {
    Name  = "${var.project}-subnet-proxy-a"
    Tier  = "Public"
    Layer = "L1-Public"
    Role  = "Proxy-DMZ-Primary"
  }
}

# --- 프록시 서브넷 (AZ-c) – HAProxy HA 노드 ---
# 프록시 HA를 위한 두 번째 AZ. 페일오버 테스트 시 시뮬레이션된
# Keepalived VIP (EIP)를 이 노드에 재연결할 수 있습니다.
resource "aws_subnet" "proxy_c" {
  vpc_id                  = aws_vpc.main.id
  cidr_block              = var.proxy_c_subnet_cidr
  availability_zone       = var.az_secondary
  map_public_ip_on_launch = false

  tags = {
    Name  = "${var.project}-subnet-proxy-c"
    Tier  = "Public"
    Layer = "L1-Public"
    Role  = "Proxy-DMZ-HA"
  }
}


# ==============================================================================
# 레이어 2–4 – 프라이빗 서브넷 (NAT 게이트웨이)
# ==============================================================================

# --- 앱 서브넷 (AZ-a) – K8s 워커 노드 기본 ---
resource "aws_subnet" "app_a" {
  vpc_id            = aws_vpc.main.id
  cidr_block        = var.app_subnet_cidr
  availability_zone = var.az_primary

  tags = {
    Name  = "${var.project}-subnet-app-a"
    Tier  = "Private"
    Layer = "L2-App"
    Role  = "K8s-Worker-Primary"
  }
}

# --- 앱 서브넷 (AZ-c) – K8s 워커 노드 HA ---
resource "aws_subnet" "app_c" {
  vpc_id            = aws_vpc.main.id
  cidr_block        = var.app_c_subnet_cidr
  availability_zone = var.az_secondary

  tags = {
    Name  = "${var.project}-subnet-app-c"
    Tier  = "Private"
    Layer = "L2-App"
    Role  = "K8s-Worker-HA"
  }
}

# --- DB 서브넷 (AZ-a) – PostgreSQL 액티브 ---
resource "aws_subnet" "db_a" {
  vpc_id            = aws_vpc.main.id
  cidr_block        = var.db_a_subnet_cidr
  availability_zone = var.az_primary

  tags = {
    Name  = "${var.project}-subnet-db-a"
    Tier  = "Private"
    Layer = "L3-DB"
    Role  = "PostgreSQL-Active"
  }
}

# --- DB 서브넷 (AZ-c) – PostgreSQL 스탠바이 ---
resource "aws_subnet" "db_c" {
  vpc_id            = aws_vpc.main.id
  cidr_block        = var.db_c_subnet_cidr
  availability_zone = var.az_secondary

  tags = {
    Name  = "${var.project}-subnet-db-c"
    Tier  = "Private"
    Layer = "L3-DB"
    Role  = "PostgreSQL-Standby"
  }
}

# --- 스토리지 서브넷 (AZ-a) – NFS 서버 ---
resource "aws_subnet" "storage_a" {
  vpc_id            = aws_vpc.main.id
  cidr_block        = var.storage_subnet_cidr
  availability_zone = var.az_primary

  tags = {
    Name  = "${var.project}-subnet-storage-a"
    Tier  = "Private"
    Layer = "L4-Storage"
    Role  = "NFS-SharedStorage"
  }
}


# ==============================================================================
# 레이어 6 – 관리 및 자동화 영역
#
# 설계:
#   1. NAT 경유 인터넷 아웃바운드 허용 – 패키지 설치 및 컨테이너 이미지 풀.
#
#   2. VPC 내부 통신 – 자동화 서버가 Ansible/Kubespray 프로비저닝을 위해
#      모든 프라이빗 계층에 접근하고, 모니터링 서버가 계층 전반에서
#      메트릭을 수집합니다.
#
#   3. 배스천이 유일한 인바운드 진입점 – 이 영역으로의 SSH 접속은
#      배스천 보안 그룹에서 발생하는 트래픽으로만 제한됩니다.
#
#   4. 이 영역의 어떤 인스턴스도 공인 IP 또는 EIP를 갖지 않습니다.
# ==============================================================================

# --- 관리 서브넷 (AZ-a) – 모니터링 + 자동화 ---
resource "aws_subnet" "management_a" {
  vpc_id                  = aws_vpc.main.id
  cidr_block              = var.management_subnet_cidr
  availability_zone       = var.az_primary
  map_public_ip_on_launch = false # 관리 영역에서 공인 IP 엄격히 금지

  tags = {
    Name  = "${var.project}-subnet-management-a"
    Tier  = "Management"
    Layer = "L6-Management"
    Role  = "Monitoring-Automation-Zone"
    Note  = "NAT 경유 인터넷 이그레스 허용 (패키지 설치용)"
  }
}


# ==============================================================================
# 미래 확장 – 컨트롤 플레인 (보조 CIDR, 네트워크만)
# ==============================================================================

# --- 컨트롤 플레인 서브넷 (AZ-a) – OpenStack 컨트롤러, 인스턴스 미배포 ---
resource "aws_subnet" "control_plane_a" {
  vpc_id            = aws_vpc.main.id
  cidr_block        = var.control_plane_subnet_cidr
  availability_zone = var.az_primary

  tags = {
    Name  = "${var.project}-subnet-control-plane-a"
    Tier  = "Private"
    Layer = "Future-ControlPlane"
    Role  = "OpenStack-Controllers-Reserved"
    Note  = "네트워크만 – OpenStack 컨트롤러는 이후 단계에서 프로비저닝"
  }

  depends_on = [aws_vpc_ipv4_cidr_block_association.secondary]
}


# ==============================================================================
# 라우트 테이블
# ==============================================================================

# ------------------------------------------------------------------------------
# 퍼블릭 라우트 테이블 (→ 인터넷 게이트웨이)
# 연결 대상: bastion_a, proxy_a, proxy_c
# ------------------------------------------------------------------------------
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.igw.id
  }

  tags = {
    Name  = "${var.project}-rt-public"
    Tier  = "Public"
    Layer = "L1"
  }
}

resource "aws_route_table_association" "bastion_a" {
  subnet_id      = aws_subnet.bastion_a.id
  route_table_id = aws_route_table.public.id
}

resource "aws_route_table_association" "proxy_a" {
  subnet_id      = aws_subnet.proxy_a.id
  route_table_id = aws_route_table.public.id
}

resource "aws_route_table_association" "proxy_c" {
  subnet_id      = aws_subnet.proxy_c.id
  route_table_id = aws_route_table.public.id
}

# ------------------------------------------------------------------------------
# 프라이빗 라우트 테이블 (→ NAT 게이트웨이)
# 연결 대상: app_a, app_c, db_a, db_c, storage_a, control_plane_a
# ------------------------------------------------------------------------------
resource "aws_route_table" "private" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.nat.id
  }

  tags = {
    Name  = "${var.project}-rt-private"
    Tier  = "Private"
    Layer = "L2-L4"
  }
}

resource "aws_route_table_association" "app_a" {
  subnet_id      = aws_subnet.app_a.id
  route_table_id = aws_route_table.private.id
}

resource "aws_route_table_association" "app_c" {
  subnet_id      = aws_subnet.app_c.id
  route_table_id = aws_route_table.private.id
}

resource "aws_route_table_association" "db_a" {
  subnet_id      = aws_subnet.db_a.id
  route_table_id = aws_route_table.private.id
}

resource "aws_route_table_association" "db_c" {
  subnet_id      = aws_subnet.db_c.id
  route_table_id = aws_route_table.private.id
}

resource "aws_route_table_association" "storage_a" {
  subnet_id      = aws_subnet.storage_a.id
  route_table_id = aws_route_table.private.id
}

resource "aws_route_table_association" "control_plane_a" {
  subnet_id      = aws_subnet.control_plane_a.id
  route_table_id = aws_route_table.private.id
}

# ------------------------------------------------------------------------------
# 관리 라우트 테이블 (조건부 NAT – management_bootstrap 변수로 제어)
# 연결 대상: management_a
#
# management_bootstrap=true  → NAT 경로 포함 (초기 프로비저닝 1단계)
# management_bootstrap=false → NAT 경로 없음  (격리 환경, 기본값)
# ------------------------------------------------------------------------------
resource "aws_route_table" "management" {
  vpc_id = aws_vpc.main.id

  dynamic "route" {
    for_each = var.management_bootstrap ? [1] : []
    content {
      cidr_block     = "0.0.0.0/0"
      nat_gateway_id = aws_nat_gateway.nat.id
    }
  }

  tags = {
    Name      = "${var.project}-rt-management"
    Tier      = "Management"
    Layer     = "L6"
    Bootstrap = var.management_bootstrap ? "enabled" : "disabled"
    Note      = var.management_bootstrap ? "부트스트랩 모드: NAT 이그레스 허용" : "격리 모드: 인터넷 경로 없음 (온프레미스 시뮬레이션)"
  }
}

resource "aws_route_table_association" "management_a" {
  subnet_id      = aws_subnet.management_a.id
  route_table_id = aws_route_table.management.id
}

# ==============================================================================
# cloud 1-network remote state — Peering Connection ID 자동 조회
#
# 목적:
#   cloud terraform apply 후 생성된 Peering ID를 수동 입력 없이 자동 조회.
#   1-network state에 peering_connection_id output이 없으면 "" 로 fallback.
# ==============================================================================
data "terraform_remote_state" "cloud_network" {
  backend = "s3"
  config = {
    bucket = "2team-terraform-state"
    key    = "cloud/network/terraform.tfstate"
    region = "ap-northeast-1"
  }
}

locals {
  # cloud 1-network apply 전이면 "" → route 생성 skip
  peering_id = try(data.terraform_remote_state.cloud_network.outputs.peering_connection_id, "")
}

# ==============================================================================
# VPC Peering 라우팅 (Peering 모드 사용 시)
#
# 목적:
#   도쿄 → 서울 VPC (172.20.0.0/16) 트래픽을 Peering Connection으로 라우팅.
#   cloud 1-network remote state에서 Peering ID 자동 조회 — 하드코딩 불필요.
#
# 적용 대상:
#   - private 라우트 테이블: app, db, storage, automation → 서울 EKS/RDS 접근
#   - management 라우트 테이블: automation EC2 → 서울 EKS kubectl 접근
# ==============================================================================
resource "aws_route" "peering_to_seoul_private" {
  count                     = local.peering_id != "" ? 1 : 0
  route_table_id            = aws_route_table.private.id
  destination_cidr_block    = var.seoul_vpc_cidr
  vpc_peering_connection_id = local.peering_id
}

resource "aws_route" "peering_to_seoul_management" {
  count                     = local.peering_id != "" ? 1 : 0
  route_table_id            = aws_route_table.management.id
  destination_cidr_block    = var.seoul_vpc_cidr
  vpc_peering_connection_id = local.peering_id
}

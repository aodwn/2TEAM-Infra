# 서브넷 CIDR 로컬 – 반복되는 CIDR 목록 참조의 단일 진실 공급원.
locals {
  proxy_cidrs = [var.proxy_a_subnet_cidr, var.proxy_c_subnet_cidr]
  app_cidrs   = [var.app_subnet_cidr, var.app_c_subnet_cidr]
  db_cidrs    = [var.db_a_subnet_cidr, var.db_c_subnet_cidr]
}

# ==============================================================================
# security_groups.tf
# Project  : Hybrid Cloud DR - Bare-Metal PoC (B2G)
# Purpose  : 네트워크 계층 간 최소 권한 / 제로 트러스트를 구현하는 보안 그룹.
#
# ┌─────────────────────────────────────────────────────────────────────────┐
# │  신뢰 흐름 (인바운드)                                                    │
# │                                                                         │
# │  인터넷 ───────────────────────────────► 프록시 SG (80/443)             │
# │  관리자 CIDR ───────────────────────────► 배스천 SG (22)                │
# │  배스천 SG ──── SSH (22) ───────────────► 모든 내부 SG                  │
# │  프록시 SG ──── 앱 트래픽 ─────────────► 앱 SG (80/8080/31080)         │
# │  앱 SG ─────── DB 쿼리 ─────────────────► DB SG (5432)                  │
# │  앱 SG ─────── NFS 마운트 ─────────────► 스토리지 SG (2049)             │
# │  DB SG ──────── NFS 마운트 ────────────► 스토리지 SG (2049)             │
# │  DB SG ──────── 레플리케이션 ──────────► DB SG (5432, 계층 내부)        │
# │                                                                         │
# │  관리 영역 (레이어 6)                                                    │
# │  모니터링 SG ── 수집 (9100/9187) ──────► 모든 계층 SG (이그레스)         │
# │  자동화 SG ──── SSH (22) ───────────────► 앱 SG + 프록시 SG (이그레스)  │
# │  배스천 SG ──── SSH (22) ───────────────► 모니터링 SG + 자동화 SG       │
# └─────────────────────────────────────────────────────────────────────────┘
#
# 순환 SG 참조 해결:
#   계층 간 양방향 규칙(proxy↔app, app↔db 등)은 CIDR 블록으로 대체하여
#   모든 규칙을 aws_security_group 인라인으로 통합합니다.
#   자기 참조(app↔app, db↔db)는 self=true로 처리합니다.
# ==============================================================================


# ==============================================================================
# 1. 배스천 보안 그룹
# ==============================================================================
resource "aws_security_group" "bastion" {
  name        = "${var.project}-sg-bastion"
  description = "Bastion host - SSH allowed from approved admin CIDRs only"
  vpc_id      = aws_vpc.main.id

  ingress {
    description = "SSH from admin IP (bastion entry point)"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = var.admin_ssh_cidrs
  }

  ingress {
    description = "SSH (22) from automation SG - Ansible agent install on bastion"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [var.management_subnet_cidr]
  }

  ingress {
    description = "Prometheus node-exporter scrape (9100) from monitoring SG"
    from_port   = 9100
    to_port     = 9100
    protocol    = "tcp"
    cidr_blocks = [var.management_subnet_cidr]
  }

  egress {
    description = "SSH jump to all internal nodes within VPC"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  egress {
    description = "Port-forward tunnel to Grafana (3000) in management zone"
    from_port   = 3000
    to_port     = 3000
    protocol    = "tcp"
    cidr_blocks = [var.management_subnet_cidr]
  }

  egress {
    description = "Port-forward tunnel to Prometheus (9090) in management zone"
    from_port   = 9090
    to_port     = 9090
    protocol    = "tcp"
    cidr_blocks = [var.management_subnet_cidr]
  }

  egress {
    description = "Promtail log push (31000) to Loki in management zone"
    from_port   = 31000
    to_port     = 31000
    protocol    = "tcp"
    cidr_blocks = [var.management_subnet_cidr]
  }

  tags = {
    Name  = "${var.project}-sg-bastion"
    Tier  = "Public"
    Layer = "L1"
    Role  = "BastionAccess"
  }
}


# ==============================================================================
# 2. 프록시 보안 그룹
# ==============================================================================
resource "aws_security_group" "proxy" {
  name        = "${var.project}-sg-proxy"
  description = "Proxy DMZ - HTTP/HTTPS from internet; SSH from bastion; forward to app tier"
  vpc_id      = aws_vpc.main.id

  ingress {
    description = "HTTP inbound from internet (HAProxy)"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description = "HTTPS inbound from internet (HAProxy)"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description     = "SSH from bastion only"
    from_port       = 22
    to_port         = 22
    protocol        = "tcp"
    security_groups = [aws_security_group.bastion.id]
  }

  ingress {
    description     = "Prometheus node-exporter scrape from monitoring SG (management zone)"
    from_port       = 9100
    to_port         = 9100
    protocol        = "tcp"
    security_groups = [aws_security_group.monitoring.id]
  }

  ingress {
    description     = "SSH provisioning from automation SG (Ansible/Kubespray - management zone)"
    from_port       = 22
    to_port         = 22
    protocol        = "tcp"
    security_groups = [aws_security_group.automation.id]
  }

  egress {
    description = "HTTPS outbound - OS/package updates via NAT"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    description = "HTTP outbound - OS/package updates via NAT"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    description = "HTTP/8080 forward to app tier (K8s worker)"
    from_port   = 8080
    to_port     = 8080
    protocol    = "tcp"
    cidr_blocks = local.app_cidrs
  }

  egress {
    description = "ingress-nginx NodePort/31080 (HTTP) to app tier"
    from_port   = 31080
    to_port     = 31080
    protocol    = "tcp"
    cidr_blocks = local.app_cidrs
  }

  egress {
    description = "HTTP/80 forward to app tier"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = local.app_cidrs
  }

  egress {
    description = "Promtail log push (31000) to Loki in management zone"
    from_port   = 31000
    to_port     = 31000
    protocol    = "tcp"
    cidr_blocks = [var.management_subnet_cidr]
  }

  tags = {
    Name  = "${var.project}-sg-proxy"
    Tier  = "Public"
    Layer = "L1"
    Role  = "DMZ-Proxy"
  }
}


# ==============================================================================
# 3. 앱 보안 그룹 (K8s 워커)
# ==============================================================================
resource "aws_security_group" "app" {
  name        = "${var.project}-sg-app"
  description = "App tier (K8s worker) - traffic from proxy SG only; SSH from bastion"
  vpc_id      = aws_vpc.main.id

  ingress {
    description     = "SSH from bastion only"
    from_port       = 22
    to_port         = 22
    protocol        = "tcp"
    security_groups = [aws_security_group.bastion.id]
  }

  ingress {
    description     = "Prometheus node-exporter scrape from monitoring SG (management zone)"
    from_port       = 9100
    to_port         = 9100
    protocol        = "tcp"
    security_groups = [aws_security_group.monitoring.id]
  }

  ingress {
    description     = "SSH provisioning from automation SG (Ansible/Kubespray - management zone)"
    from_port       = 22
    to_port         = 22
    protocol        = "tcp"
    security_groups = [aws_security_group.automation.id]
  }

  # TS-13
  ingress {
    description     = "kubelet API (10250) from automation SG - control plane to worker node (TS-13)"
    from_port       = 10250
    to_port         = 10250
    protocol        = "tcp"
    security_groups = [aws_security_group.automation.id]
  }

  # TS-06
  ingress {
    description = "Calico VXLAN (UDP 4789) from VPC - pod-to-pod overlay network (TS-06)"
    from_port   = 4789
    to_port     = 4789
    protocol    = "udp"
    cidr_blocks = [var.vpc_cidr]
  }

  ingress {
    description = "HTTP/8080 from proxy tier"
    from_port   = 8080
    to_port     = 8080
    protocol    = "tcp"
    cidr_blocks = local.proxy_cidrs
  }

  ingress {
    description = "ingress-nginx NodePort/31080 (HTTP) from proxy tier"
    from_port   = 31080
    to_port     = 31080
    protocol    = "tcp"
    cidr_blocks = local.proxy_cidrs
  }

  ingress {
    description = "HTTP/80 from proxy tier"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = local.proxy_cidrs
  }

  # TS-05: inter-worker kubelet (self)
  ingress {
    description = "kubelet API (10250) from app SG - inter-worker metrics-server scraping (TS-05)"
    from_port   = 10250
    to_port     = 10250
    protocol    = "tcp"
    self        = true
  }

  egress {
    description = "HTTPS outbound - container image pull and package updates via NAT"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    description = "HTTP outbound - package updates via NAT"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    description = "k8s API server to control plane (kubeadm join)"
    from_port   = 6443
    to_port     = 6443
    protocol    = "tcp"
    cidr_blocks = [var.management_subnet_cidr]
  }

  # TS-03
  egress {
    description = "kubelet API (10250) to control plane - worker to master metrics scraping (TS-03)"
    from_port   = 10250
    to_port     = 10250
    protocol    = "tcp"
    cidr_blocks = [var.management_subnet_cidr]
  }

  # TS-06
  egress {
    description = "Calico VXLAN (UDP 4789) to VPC - pod-to-pod overlay network (TS-06)"
    from_port   = 4789
    to_port     = 4789
    protocol    = "udp"
    cidr_blocks = [var.vpc_cidr]
  }

  egress {
    description = "PostgreSQL query to DB tier"
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    cidr_blocks = local.db_cidrs
  }

  egress {
    description = "NFS mount to storage tier"
    from_port   = 2049
    to_port     = 2049
    protocol    = "tcp"
    cidr_blocks = [var.storage_subnet_cidr]
  }

  # TS-03: inter-worker kubelet (self)
  egress {
    description = "kubelet API (10250) to app SG - inter-worker metrics-server scraping (TS-03)"
    from_port   = 10250
    to_port     = 10250
    protocol    = "tcp"
    self        = true
  }

  tags = {
    Name  = "${var.project}-sg-app"
    Tier  = "Private"
    Layer = "L2"
    Role  = "K8s-Worker"
  }
}


# ==============================================================================
# 4. 데이터베이스 보안 그룹 (PostgreSQL HA 클러스터)
# ==============================================================================
resource "aws_security_group" "db" {
  name        = "${var.project}-sg-db"
  description = "DB tier - PostgreSQL from app SG only; intra-tier replication; SSH from bastion"
  vpc_id      = aws_vpc.main.id

  ingress {
    description     = "SSH from bastion only"
    from_port       = 22
    to_port         = 22
    protocol        = "tcp"
    security_groups = [aws_security_group.bastion.id]
  }

  ingress {
    description = "PostgreSQL streaming replication (active-standby, within DB subnet)"
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    cidr_blocks = local.db_cidrs
  }

  ingress {
    description     = "Prometheus node-exporter scrape from monitoring SG (management zone)"
    from_port       = 9100
    to_port         = 9100
    protocol        = "tcp"
    security_groups = [aws_security_group.monitoring.id]
  }

  ingress {
    description     = "PostgreSQL exporter (9187) scrape from monitoring SG (management zone)"
    from_port       = 9187
    to_port         = 9187
    protocol        = "tcp"
    security_groups = [aws_security_group.monitoring.id]
  }

  ingress {
    description = "PostgreSQL (5432) from app tier"
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    cidr_blocks = local.app_cidrs
  }

  ingress {
    description     = "SSH (22) from automation SG - Ansible provisioning to DB tier"
    from_port       = 22
    to_port         = 22
    protocol        = "tcp"
    security_groups = [aws_security_group.automation.id]
  }

  ingress {
    description = "PostgreSQL (5432) from AWS cloud VPC - DMS CDC replication source"
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    cidr_blocks = [var.seoul_vpc_cidr]
  }

  # DB replication self-reference
  ingress {
    description = "PostgreSQL replication (5432) ingress from DB SG self - streaming replication"
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    self        = true
  }

  egress {
    description = "HTTPS outbound - package updates via NAT"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    description = "HTTP outbound - package updates via NAT"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    description = "NFS mount to storage tier (DB backup / shared volume)"
    from_port   = 2049
    to_port     = 2049
    protocol    = "tcp"
    cidr_blocks = [var.storage_subnet_cidr]
  }

  egress {
    description = "Promtail log push (31000) to Loki in management zone"
    from_port   = 31000
    to_port     = 31000
    protocol    = "tcp"
    cidr_blocks = [var.management_subnet_cidr]
  }

  # DB replication self-reference
  egress {
    description = "PostgreSQL replication (5432) egress to DB SG self - streaming replication"
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    self        = true
  }

  egress {
    description = "PostgreSQL outbound to Seoul RDS via VPC Peering"
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    cidr_blocks = [var.seoul_vpc_cidr]
  }

  tags = {
    Name  = "${var.project}-sg-db"
    Tier  = "Private"
    Layer = "L3"
    Role  = "PostgreSQL-HA"
  }
}


# ==============================================================================
# 5. 스토리지 보안 그룹 (NFS 서버)
# ==============================================================================
resource "aws_security_group" "storage" {
  name        = "${var.project}-sg-storage"
  description = "Storage tier - NFS from app SG and DB SG only; SSH from bastion"
  vpc_id      = aws_vpc.main.id

  ingress {
    description     = "SSH from bastion only"
    from_port       = 22
    to_port         = 22
    protocol        = "tcp"
    security_groups = [aws_security_group.bastion.id]
  }

  ingress {
    description     = "Prometheus node-exporter scrape from monitoring SG (management zone)"
    from_port       = 9100
    to_port         = 9100
    protocol        = "tcp"
    security_groups = [aws_security_group.monitoring.id]
  }

  ingress {
    description     = "Harbor HTTPS (443) from app SG - K8s worker image pull (TS-06)"
    from_port       = 443
    to_port         = 443
    protocol        = "tcp"
    security_groups = [aws_security_group.app.id]
  }

  ingress {
    description     = "Harbor HTTPS (443) from automation SG - docker push/pull from control plane"
    from_port       = 443
    to_port         = 443
    protocol        = "tcp"
    security_groups = [aws_security_group.automation.id]
  }

  ingress {
    description     = "Harbor HTTP API (80) from automation SG - image build/push"
    from_port       = 80
    to_port         = 80
    protocol        = "tcp"
    security_groups = [aws_security_group.automation.id]
  }

  ingress {
    description     = "Harbor HTTPS (443) from monitoring SG - K8s worker image pull"
    from_port       = 443
    to_port         = 443
    protocol        = "tcp"
    security_groups = [aws_security_group.monitoring.id]
  }

  ingress {
    description = "NFS (2049) from app tier"
    from_port   = 2049
    to_port     = 2049
    protocol    = "tcp"
    cidr_blocks = local.app_cidrs
  }

  ingress {
    description = "NFS (2049) from DB tier"
    from_port   = 2049
    to_port     = 2049
    protocol    = "tcp"
    cidr_blocks = local.db_cidrs
  }

  ingress {
    description = "NFS (2049) from monitoring tier (monitoring-01 as k8s worker)"
    from_port   = 2049
    to_port     = 2049
    protocol    = "tcp"
    cidr_blocks = [var.management_subnet_cidr]
  }

  ingress {
    description     = "SSH (22) from automation SG - Ansible provisioning to storage tier"
    from_port       = 22
    to_port         = 22
    protocol        = "tcp"
    security_groups = [aws_security_group.automation.id]
  }

  egress {
    description = "HTTPS outbound - package updates via NAT"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    description = "HTTP outbound - package updates via NAT"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    description = "Promtail log push (31000) to Loki in management zone"
    from_port   = 31000
    to_port     = 31000
    protocol    = "tcp"
    cidr_blocks = [var.management_subnet_cidr]
  }

  tags = {
    Name  = "${var.project}-sg-storage"
    Tier  = "Private"
    Layer = "L4"
    Role  = "NFS-SharedStorage"
  }
}


# ==============================================================================
# 관리 영역 보안 그룹 (레이어 6)
# ==============================================================================

# ------------------------------------------------------------------------------
# 6a. 모니터링 보안 그룹 (Prometheus / Grafana)
# ------------------------------------------------------------------------------
resource "aws_security_group" "monitoring" {
  name        = "${var.project}-sg-monitoring"
  description = "Management zone - Monitoring (Prometheus/Grafana); SSH and UI via bastion tunnel only"
  vpc_id      = aws_vpc.main.id

  ingress {
    description     = "SSH from bastion only (management zone entry)"
    from_port       = 22
    to_port         = 22
    protocol        = "tcp"
    security_groups = [aws_security_group.bastion.id]
  }

  ingress {
    description     = "Grafana UI (3000) via bastion SSH tunnel only"
    from_port       = 3000
    to_port         = 3000
    protocol        = "tcp"
    security_groups = [aws_security_group.bastion.id]
  }

  ingress {
    description     = "Prometheus UI (9090) via bastion SSH tunnel only"
    from_port       = 9090
    to_port         = 9090
    protocol        = "tcp"
    security_groups = [aws_security_group.bastion.id]
  }

  ingress {
    description = "kubelet API (10250) from automation SG - control plane to worker node (kubectl logs/exec)"
    from_port   = 10250
    to_port     = 10250
    protocol    = "tcp"
    cidr_blocks = [var.management_subnet_cidr]
  }

  ingress {
    description = "SSH (22) from automation SG - Kubespray provisioning to monitoring node"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [var.management_subnet_cidr]
  }

  # TS-06
  ingress {
    description = "Calico VXLAN (UDP 4789) from VPC - pod-to-pod overlay network"
    from_port   = 4789
    to_port     = 4789
    protocol    = "udp"
    cidr_blocks = [var.vpc_cidr]
  }

  ingress {
    description = "Loki NodePort (31000) from DB tier - Promtail log push"
    from_port   = 31000
    to_port     = 31000
    protocol    = "tcp"
    cidr_blocks = local.db_cidrs
  }

  ingress {
    description = "Loki NodePort (31000) from proxy tier - Promtail log push"
    from_port   = 31000
    to_port     = 31000
    protocol    = "tcp"
    cidr_blocks = local.proxy_cidrs
  }

  ingress {
    description = "Loki NodePort (31000) from bastion tier - Promtail log push"
    from_port   = 31000
    to_port     = 31000
    protocol    = "tcp"
    cidr_blocks = [var.bastion_subnet_cidr]
  }

  ingress {
    description = "Loki NodePort (31000) from storage tier - Promtail log push"
    from_port   = 31000
    to_port     = 31000
    protocol    = "tcp"
    cidr_blocks = [var.storage_subnet_cidr]
  }

  egress {
    description = "Scrape node-exporter (9100) from proxy tier"
    from_port   = 9100
    to_port     = 9100
    protocol    = "tcp"
    cidr_blocks = local.proxy_cidrs
  }

  egress {
    description = "Scrape node-exporter (9100) from app tier"
    from_port   = 9100
    to_port     = 9100
    protocol    = "tcp"
    cidr_blocks = local.app_cidrs
  }

  egress {
    description = "Scrape node-exporter (9100) from DB tier"
    from_port   = 9100
    to_port     = 9100
    protocol    = "tcp"
    cidr_blocks = local.db_cidrs
  }

  egress {
    description = "Scrape postgres-exporter (9187) from DB tier"
    from_port   = 9187
    to_port     = 9187
    protocol    = "tcp"
    cidr_blocks = local.db_cidrs
  }

  egress {
    description = "Scrape node-exporter (9100) from storage tier"
    from_port   = 9100
    to_port     = 9100
    protocol    = "tcp"
    cidr_blocks = [var.storage_subnet_cidr]
  }

  egress {
    description = "Scrape node-exporter (9100) from management zone (monitoring self + automation)"
    from_port   = 9100
    to_port     = 9100
    protocol    = "tcp"
    cidr_blocks = [var.management_subnet_cidr]
  }

  egress {
    description = "Scrape node-exporter (9100) from bastion tier"
    from_port   = 9100
    to_port     = 9100
    protocol    = "tcp"
    cidr_blocks = [var.bastion_subnet_cidr]
  }

  egress {
    description = "HTTPS outbound - package install and Docker image pull via NAT"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    description = "HTTP outbound - package install via NAT"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    description = "K8s API server (6443) to control plane (kubeadm join)"
    from_port   = 6443
    to_port     = 6443
    protocol    = "tcp"
    cidr_blocks = [var.management_subnet_cidr]
  }

  egress {
    description = "NFS mount to storage tier (monitoring-01 as k8s worker)"
    from_port   = 2049
    to_port     = 2049
    protocol    = "tcp"
    cidr_blocks = [var.storage_subnet_cidr]
  }

  # TS-06
  egress {
    description = "Calico VXLAN (UDP 4789) to VPC - pod-to-pod overlay network"
    from_port   = 4789
    to_port     = 4789
    protocol    = "udp"
    cidr_blocks = [var.vpc_cidr]
  }

  tags = {
    Name  = "${var.project}-sg-monitoring"
    Tier  = "Management"
    Layer = "L6"
    Role  = "Monitoring-ManagementZone"
    Note  = "NAT 경유 인터넷 이그레스 허용 (패키지 설치용)"
  }
}

# ------------------------------------------------------------------------------
# 6b. 자동화 보안 그룹 (Ansible / Kubespray)
# ------------------------------------------------------------------------------
resource "aws_security_group" "automation" {
  name        = "${var.project}-sg-automation"
  description = "Management zone - Automation (Ansible/Kubespray); outbound SSH to app and proxy tiers"
  vpc_id      = aws_vpc.main.id

  ingress {
    description     = "SSH from bastion only (management zone entry)"
    from_port       = 22
    to_port         = 22
    protocol        = "tcp"
    security_groups = [aws_security_group.bastion.id]
  }

  ingress {
    description = "k8s API server from worker nodes (kubeadm join)"
    from_port   = 6443
    to_port     = 6443
    protocol    = "tcp"
    cidr_blocks = local.app_cidrs
  }

  ingress {
    description = "Prometheus node-exporter scrape (9100) from monitoring SG - control plane metrics"
    from_port   = 9100
    to_port     = 9100
    protocol    = "tcp"
    cidr_blocks = [var.management_subnet_cidr]
  }

  # TS-04
  ingress {
    description = "kubelet API (10250) from worker nodes - metrics-server scraping (TS-04)"
    from_port   = 10250
    to_port     = 10250
    protocol    = "tcp"
    cidr_blocks = local.app_cidrs
  }

  ingress {
    description = "K8s API server (6443) from monitoring node - worker kubelet join"
    from_port   = 6443
    to_port     = 6443
    protocol    = "tcp"
    cidr_blocks = [var.management_subnet_cidr]
  }

  # TS-06
  ingress {
    description = "Calico VXLAN (UDP 4789) from VPC - pod-to-pod overlay network (TS-06)"
    from_port   = 4789
    to_port     = 4789
    protocol    = "udp"
    cidr_blocks = [var.vpc_cidr]
  }

  egress {
    description = "SSH provisioning to app tier (Ansible playbook / Kubespray)"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = local.app_cidrs
  }

  egress {
    description = "SSH provisioning to proxy tier (HAProxy / Keepalived via Ansible)"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = local.proxy_cidrs
  }

  egress {
    description = "SSH provisioning to DB tier (PostgreSQL HA via Ansible)"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = local.db_cidrs
  }

  egress {
    description = "SSH provisioning to storage tier (NFS server via Ansible)"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [var.storage_subnet_cidr]
  }

  egress {
    description = "SSH (22) to bastion subnet - Ansible provisioning"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [var.bastion_subnet_cidr]
  }

  egress {
    description = "SSH (22) to monitoring SG - Kubespray provisioning"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [var.management_subnet_cidr]
  }

  egress {
    description = "HTTPS outbound - package install and image pull via NAT"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    description = "HTTP outbound - package install via NAT"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  # TS-01
  egress {
    description = "DNS UDP query via NAT (TS-01: apt-get update failure - root cause)"
    from_port   = 53
    to_port     = 53
    protocol    = "udp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    description = "DNS TCP query via NAT (large DNS response fallback)"
    from_port   = 53
    to_port     = 53
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    description = "kubelet API (10250) to app tier - control plane to worker node communication"
    from_port   = 10250
    to_port     = 10250
    protocol    = "tcp"
    cidr_blocks = local.app_cidrs
  }

  # TS-02
  egress {
    description = "kubelet API (10250) to master self - metrics-server scraping control plane node (TS-02)"
    from_port   = 10250
    to_port     = 10250
    protocol    = "tcp"
    cidr_blocks = [var.management_subnet_cidr]
  }

  # TS-06
  egress {
    description = "Calico VXLAN (UDP 4789) to VPC - pod-to-pod overlay network (TS-06)"
    from_port   = 4789
    to_port     = 4789
    protocol    = "udp"
    cidr_blocks = [var.vpc_cidr]
  }

  tags = {
    Name  = "${var.project}-sg-automation"
    Tier  = "Management"
    Layer = "L6"
    Role  = "Automation-ManagementZone"
    Note  = "NAT 경유 인터넷 이그레스 허용 (패키지 설치용)"
  }
}

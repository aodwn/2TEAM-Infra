# ==============================================================================
# instances.tf
# Project  : Hybrid Cloud DR - Bare-Metal PoC (B2G)
# Purpose  : EC2 인스턴스 정의 – 총 10개 노드 (Ubuntu 22.04 LTS)

data "aws_caller_identity" "current" {}
#
# 노드 배치 요약:
# ┌────────────────────────┬──────┬──────────────────┬────────────────────┐
# │  역할                   │  수량│  서브넷           │  SG                │
# ├────────────────────────┼──────┼──────────────────┼────────────────────┤
# │  배스천 호스트         │   1  │  bastion_a (공개)│  bastion           │
# │  HAProxy / Keepalived  │   2  │  proxy_a/c (공개)│  proxy             │
# │  K8s 워커 노드         │   2  │  app_a/c   (사설)│  app               │
# │  PostgreSQL HA 클러스터│   2  │  db_a/c    (사설)│  db                │
# │  NFS 스토리지 서버     │   1  │  storage_a (사설)│  storage           │
# │  모니터링 서버         │   1  │  management_a    │  monitoring        │
# │  자동화 및 제어        │   1  │  management_a    │  automation        │
# └────────────────────────┴──────┴──────────────────┴────────────────────┘
#
# EIP 할당:
#   bastion   → aws_eip.bastion    (관리자 SSH 진입점)
#   proxy[0]  → aws_eip.proxy_vip  (시뮬레이션된 Keepalived VIP)
#   관리 노드 → EIP 없음 (격리 영역, 공인 IP 없음)
# ==============================================================================

locals {
  # ---------------------------------------------------------------------------
  # userdata_base – 공통 부트스트랩 (bastion, proxy, app, db, storage)
  # ---------------------------------------------------------------------------
  userdata_base = <<-EOF
    #!/bin/bash
    set -euxo pipefail
    export DEBIAN_FRONTEND=noninteractive

    # IPv4 강제 설정 — IPv6 우선 시도로 인한 apt 실패 방지
    echo 'Acquire::ForceIPv4 "true";' > /etc/apt/apt.conf.d/99force-ipv4

    # 인터넷 연결 대기 — 퍼블릭 서브넷(bastion/proxy)은 EIP 연결 전
    # 공인 IP가 없어 userdata 실행 시점에 인터넷 접근이 안 될 수 있음
    # EIP 연결 완료까지 최대 5분 대기
    echo "Waiting for internet connectivity..."
    until curl -s --max-time 5 http://ap-northeast-1.ec2.archive.ubuntu.com > /dev/null 2>&1; do
      echo "No internet yet, retrying in 15s..."
      sleep 15
    done
    echo "Internet connectivity confirmed."

    apt-get update -y
    apt-get upgrade -y --no-install-recommends
    timedatectl set-timezone Asia/Seoul

    snap install amazon-ssm-agent --classic 2>/dev/null || \
      apt-get install -y amazon-ssm-agent 2>/dev/null || true
    systemctl enable --now snap.amazon-ssm-agent.amazon-ssm-agent 2>/dev/null || \
      systemctl enable --now amazon-ssm-agent 2>/dev/null || true

    apt-get install -y curl wget unzip jq net-tools
  EOF

  # ---------------------------------------------------------------------------
  # userdata_monitoring – monitoring 전용
  #
  # K8s 워커 노드 역할만 수행. Kubespray가 SSH로 접속해 K8s를 설치하므로
  # 기본 패키지 외 별도 설치 불필요.
  # ---------------------------------------------------------------------------
  userdata_monitoring = <<-EOF
    #!/bin/bash
    set -euxo pipefail
    export DEBIAN_FRONTEND=noninteractive

    echo 'Acquire::ForceIPv4 "true";' > /etc/apt/apt.conf.d/99force-ipv4

    apt-get update -y
    apt-get upgrade -y --no-install-recommends
    timedatectl set-timezone Asia/Seoul

    snap install amazon-ssm-agent --classic 2>/dev/null || \
      apt-get install -y amazon-ssm-agent 2>/dev/null || true
    systemctl enable --now snap.amazon-ssm-agent.amazon-ssm-agent 2>/dev/null || \
      systemctl enable --now amazon-ssm-agent 2>/dev/null || true

    apt-get install -y curl wget unzip jq net-tools
  EOF

  # ---------------------------------------------------------------------------
  # userdata_management – automation 전용
  #
  # 16KB userdata 제한 우회: 소용량 부트스트랩만 userdata에 포함하고
  # 실제 설치 스크립트는 S3(setup-automation.sh)에서 다운로드 후 실행.
  #
  # 실제 스크립트: aws_s3_object.automation_setup (이 파일 하단)
  # 로그 확인: tail -f /var/log/setup-automation.log
  # ---------------------------------------------------------------------------
  userdata_management = <<-EOF
    #!/bin/bash
    set -euxo pipefail
    export DEBIAN_FRONTEND=noninteractive

    echo 'Acquire::ForceIPv4 "true";' > /etc/apt/apt.conf.d/99force-ipv4

    apt-get update -y
    apt-get install -y curl unzip

    # AWS CLI v2 설치
    curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" -o /tmp/awscliv2.zip
    unzip -q /tmp/awscliv2.zip -d /tmp
    /tmp/aws/install
    rm -rf /tmp/awscliv2.zip /tmp/aws

    # S3에서 실제 설치 스크립트 다운로드 후 실행
    echo "[$(date)] S3에서 setup-automation.sh 다운로드 중..." >> /var/log/setup-automation.log
    aws s3 cp s3://2team-terraform-state/onpre/setup-automation.sh /tmp/setup-automation.sh
    sed -i 's/\r//' /tmp/setup-automation.sh
    chmod +x /tmp/setup-automation.sh
    bash /tmp/setup-automation.sh >> /var/log/setup-automation.log 2>&1

    echo "Management bootstrap complete." >> /var/log/setup-automation.log
  EOF
}

# ==============================================================================
# 배스천 호스트 (1개 노드 – 퍼블릭 / AZ-a)
# 단일 관리자 점프 호스트. EIP가 안정적인 공인 SSH 엔드포인트를 제공합니다.
# ==============================================================================
resource "aws_instance" "bastion" {
  ami                         = var.ami_id
  instance_type               = var.bastion_instance_type
  subnet_id                   = aws_subnet.bastion_a.id
  key_name                    = var.key_pair_name
  vpc_security_group_ids      = [aws_security_group.bastion.id]
  associate_public_ip_address = true  # EIP 연결 전 임시 공인 IP; EIP 연결 시 자동 해제됨

  user_data = local.userdata_base

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.bastion_root_volume_size
    encrypted             = true
    delete_on_termination = true
    tags                  = { Name = "${var.project}-bastion-root-vol" }
  }

  tags = {
    Name        = "${var.project}-bastion-01"
    Project     = var.project
    Environment = var.environment
    Tier        = "Public"
    Layer       = "L1"
    Role        = "Bastion"
  }
}

resource "aws_eip_association" "bastion" {
  instance_id   = aws_instance.bastion.id
  allocation_id = aws_eip.bastion.id
}

# ==============================================================================
# HAPROXY / KEEPALIVED (2개 노드 – 퍼블릭 / AZ-a & AZ-c)
# HA를 위한 두 노드. proxy[0]이 Keepalived 시뮬레이션을 위해 VIP EIP를 수신합니다.
# 페일오버 테스트 시: aws_eip.proxy_vip를 proxy[1]에 재연결합니다.
# ==============================================================================
resource "aws_instance" "proxy" {
  count = 2

  ami                         = var.ami_id
  instance_type               = var.proxy_instance_type
  subnet_id                   = count.index == 0 ? aws_subnet.proxy_a.id : aws_subnet.proxy_c.id
  key_name                    = var.key_pair_name
  vpc_security_group_ids      = [aws_security_group.proxy.id]
  # proxy[0]: 기존 인스턴스가 true로 생성됨 (EIP 연결 시 자동 해제)
  # proxy[1]: 기존 인스턴스가 false로 생성됨 (EIP 없음, 공인 IP 불필요)
  associate_public_ip_address = count.index == 0 ? true : false

  # proxy-01, proxy-02 모두 IAM Profile 부착 — EIP Failover(ec2:AssociateAddress)용
  iam_instance_profile = aws_iam_instance_profile.proxy_route53.name

  user_data = local.userdata_base

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.proxy_root_volume_size
    encrypted             = true
    delete_on_termination = true
    tags                  = { Name = "${var.project}-proxy-0${count.index + 1}-root-vol" }
  }

  tags = {
    Name        = "${var.project}-proxy-0${count.index + 1}"
    Project     = var.project
    Environment = var.environment
    Tier        = "Public"
    Layer       = "L1"
    Role        = count.index == 0 ? "HAProxy-Primary" : "HAProxy-Standby"
    HAGroup     = "haproxy-keepalived"
    Sequence    = tostring(count.index + 1)
  }
}

# Keepalived VIP 시뮬레이션 – 기본 프록시 노드에 EIP 연결.
# 페일오버 테스트 시 VIP 마이그레이션 시뮬레이션을 위해 proxy[1]에 재연결합니다.
resource "aws_eip_association" "proxy_vip" {
  instance_id   = aws_instance.proxy[0].id
  allocation_id = aws_eip.proxy_vip.id
}

# ==============================================================================
# K8S 워커 노드 (2개 노드 – 프라이빗 / AZ-a & AZ-c)
# Kubernetes를 통해 Docker/containerd에서 Java Spring Boot 애플리케이션을 실행합니다.
# ==============================================================================
resource "aws_instance" "app" {
  count = 2

  ami                    = var.ami_id
  instance_type          = var.app_instance_type
  subnet_id              = count.index == 0 ? aws_subnet.app_a.id : aws_subnet.app_c.id
  key_name               = var.key_pair_name
  vpc_security_group_ids = [aws_security_group.app.id]

  user_data = local.userdata_base

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.app_root_volume_size
    encrypted             = true
    delete_on_termination = true
    tags                  = { Name = "${var.project}-app-0${count.index + 1}-root-vol" }
  }

  tags = {
    Name        = "${var.project}-app-0${count.index + 1}"
    Project     = var.project
    Environment = var.environment
    Tier        = "Private"
    Layer       = "L2"
    Role        = "K8s-Worker"
    HAGroup     = "k8s-workers"
    Sequence    = tostring(count.index + 1)
  }
}

# ==============================================================================
# POSTGRESQL HA 클러스터 (2개 노드 – 프라이빗 / AZ-a 액티브, AZ-c 스탠바이)
# 액티브와 스탠바이 노드 간 스트리밍 레플리케이션.
# ==============================================================================
resource "aws_instance" "db" {
  count = 2

  ami                         = var.ami_id
  instance_type               = var.db_instance_type
  subnet_id                   = count.index == 0 ? aws_subnet.db_a.id : aws_subnet.db_c.id
  key_name                    = var.key_pair_name
  vpc_security_group_ids      = [aws_security_group.db.id]
  iam_instance_profile        = aws_iam_instance_profile.db.name
  # 크로스 리전 VPC Peering(서울 172.20.x.x)에서 오는 DMS 패킷 드롭 방지
  source_dest_check           = false

  user_data = local.userdata_base

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.db_root_volume_size
    encrypted             = true
    delete_on_termination = true
    tags                  = { Name = "${var.project}-db-0${count.index + 1}-root-vol" }
  }

  # PostgreSQL 데이터 디렉터리 전용 데이터 볼륨
  ebs_block_device {
    device_name           = "/dev/sdb"
    volume_type           = "gp3"
    volume_size           = var.db_data_volume_size
    encrypted             = true
    delete_on_termination = true # PoC 환경: destroy 시 볼륨 자동 삭제 (운영 환경에서는 false로 변경)
    tags                  = { Name = "${var.project}-db-0${count.index + 1}-data-vol" }
  }

  tags = {
    Name        = "${var.project}-db-0${count.index + 1}"
    Project     = var.project
    Environment = var.environment
    Tier        = "Private"
    Layer       = "L3"
    Role        = count.index == 0 ? "PostgreSQL-Active" : "PostgreSQL-Standby"
    HAGroup     = "postgresql-streaming-replication"
    Sequence    = tostring(count.index + 1)
  }
}

# ==============================================================================
# NFS 스토리지 서버 (1개 노드 – 프라이빗 / AZ-a)
# SAN/NAS 공유 스토리지를 시뮬레이션합니다. 앱 및 DB 계층에서 마운트합니다.
# ==============================================================================
resource "aws_instance" "storage" {
  ami                    = var.ami_id
  instance_type          = var.storage_instance_type
  subnet_id              = aws_subnet.storage_a.id
  key_name               = var.key_pair_name
  vpc_security_group_ids = [aws_security_group.storage.id]

  user_data = local.userdata_base

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.storage_root_volume_size
    encrypted             = true
    delete_on_termination = true
    tags                  = { Name = "${var.project}-storage-root-vol" }
  }

  # NFS 내보내기 전용 볼륨
  ebs_block_device {
    device_name           = "/dev/sdb"
    volume_type           = "gp3"
    volume_size           = var.storage_nfs_volume_size
    encrypted             = true
    delete_on_termination = true # PoC 환경: destroy 시 볼륨 자동 삭제 (운영 환경에서는 false로 변경)
    tags                  = { Name = "${var.project}-storage-nfs-vol" }
  }

  tags = {
    Name        = "${var.project}-storage-01"
    Project     = var.project
    Environment = var.environment
    Tier        = "Private"
    Layer       = "L4"
    Role        = "NFS-SharedStorage"
  }
}

# ==============================================================================
# 관리 영역 – 모니터링 서버 (1개 노드 – 관리 / AZ-a)
# Prometheus + Grafana를 실행합니다. 관리 및 자동화 영역에서 엄격히 격리됩니다.
# 공인 IP 없음. UI는 배스천 SSH 포트포워드 터널을 통해서만 접근 가능합니다.
# ==============================================================================
resource "aws_instance" "monitoring" {
  ami                         = var.ami_id
  instance_type               = var.monitoring_instance_type
  subnet_id                   = aws_subnet.management_a.id
  key_name                    = var.key_pair_name
  vpc_security_group_ids      = [aws_security_group.monitoring.id]
  associate_public_ip_address = false # 관리 영역: 설계상 공인 IP 없음

  user_data = local.userdata_monitoring

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.monitoring_root_volume_size
    encrypted             = true
    delete_on_termination = true
    tags                  = { Name = "${var.project}-monitoring-root-vol" }
  }

  # Prometheus TSDB 및 Grafana 영구 데이터 전용 볼륨
  ebs_block_device {
    device_name           = "/dev/sdb"
    volume_type           = "gp3"
    volume_size           = var.monitoring_data_volume_size
    encrypted             = true
    delete_on_termination = true # PoC 환경: destroy 시 볼륨 자동 삭제 (운영 환경에서는 false로 변경)
    tags                  = { Name = "${var.project}-monitoring-data-vol" }
  }

  tags = {
    Name        = "${var.project}-monitoring-01"
    Project     = var.project
    Environment = var.environment
    Tier        = "Management"
    Layer       = "L6"
    Role        = "Monitoring-PrometheusGrafana"
    Zone        = "Management-Automation-Zone"
  }

  depends_on = [aws_s3_object.automation_setup]
}

# ==============================================================================
# 관리 영역 – 자동화 및 제어 서버 (1개 노드 – 관리 / AZ-a)
# Ansible 컨트롤 노드 + K8s 프로비저닝을 위한 Kubespray를 실행합니다.
# 관리 영역에서 엄격히 격리됩니다. 다른 계층으로 아웃바운드 SSH를 시작합니다.
# 공인 IP 없음. 배스천 점프 호스트를 통해서만 진입합니다.
# ==============================================================================
resource "aws_instance" "automation" {
  ami                         = var.ami_id
  instance_type               = var.automation_instance_type
  subnet_id                   = aws_subnet.management_a.id
  key_name                    = var.key_pair_name
  vpc_security_group_ids      = [aws_security_group.automation.id]
  associate_public_ip_address = false # 관리 영역: 설계상 공인 IP 없음
  iam_instance_profile        = aws_iam_instance_profile.automation.name

  user_data = local.userdata_management

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.automation_root_volume_size
    encrypted             = true
    delete_on_termination = true
    tags                  = { Name = "${var.project}-automation-root-vol" }
  }

  # Ansible 롤, Kubespray 저장소 및 프로비저닝 아티팩트 전용 볼륨
  ebs_block_device {
    device_name           = "/dev/sdb"
    volume_type           = "gp3"
    volume_size           = var.automation_data_volume_size
    encrypted             = true
    delete_on_termination = true # PoC 환경: destroy 시 볼륨 자동 삭제 (운영 환경에서는 false로 변경)
    tags                  = { Name = "${var.project}-automation-data-vol" }
  }

  tags = {
    Name        = "${var.project}-automation-01"
    Project     = var.project
    Environment = var.environment
    Tier        = "Management"
    Layer       = "L6"
    Role        = "Automation-AnsibleKubespray"
    Zone        = "Management-Automation-Zone"
  }

  depends_on = [aws_s3_object.automation_setup]
}

# ==============================================================================
# Ansible Inventory 자동 생성
# terraform apply 실행 시 실제 인스턴스 IP로 ansible/inventory/hosts.ini 갱신.
# 수동으로 IP를 관리할 필요 없음.
# ==============================================================================
resource "local_file" "ansible_inventory" {
  filename        = "${path.module}/ansible/inventory/hosts.ini"
  file_permission = "0644"

  content = <<-INI
    [bastion]
    bastion-01 ansible_host=${aws_instance.bastion.private_ip}

    [proxy]
    proxy-01 ansible_host=${aws_instance.proxy[0].private_ip} haproxy_state=MASTER haproxy_priority=100
    proxy-02 ansible_host=${aws_instance.proxy[1].private_ip} haproxy_state=BACKUP haproxy_priority=90

    [app]
    app-01 ansible_host=${aws_instance.app[0].private_ip}
    app-02 ansible_host=${aws_instance.app[1].private_ip}

    [db]
    db-01 ansible_host=${aws_instance.db[0].private_ip} pg_role=primary
    db-02 ansible_host=${aws_instance.db[1].private_ip} pg_role=standby

    [storage]
    storage-01 ansible_host=${aws_instance.storage.private_ip}

    [monitoring]
    monitoring-01 ansible_host=${aws_instance.monitoring.private_ip}

    [automation]
    automation-01 ansible_host=${aws_instance.automation.private_ip}

    [kubernetes_master]
    automation-01

    [kubernetes_worker]
    app-01
    app-02
    monitoring-01

    [kubernetes:children]
    kubernetes_master
    kubernetes_worker

    [cicd]
    automation-01

    [db_primary]
    db-primary ansible_host=${aws_instance.db[0].private_ip} pg_role=primary

    [db_standby]
    db-standby ansible_host=${aws_instance.db[1].private_ip} pg_role=standby

    [workers]
    worker-01 ansible_host=${aws_instance.app[0].private_ip}
    worker-02 ansible_host=${aws_instance.app[1].private_ip}

    [control_plane]
    cp-01 ansible_host=${aws_instance.automation.private_ip}

    [harbor_nfs]
    harbor-01 ansible_host=${aws_instance.storage.private_ip}
  INI
}

# ==============================================================================
# automation 설치 스크립트 S3 업로드
#
# userdata 16KB 제한 우회: 전체 설치 스크립트를 S3에 업로드하고
# userdata_management(소용량 부트스트랩)에서 다운로드해 실행.
#
# 스크립트 수정 시 terraform apply 만으로 S3 반영 가능.
# 인스턴스 재생성 없이 수동 재실행:
#   aws s3 cp s3://2team-terraform-state/onpre/setup-automation.sh /tmp/setup-automation.sh
#   bash /tmp/setup-automation.sh >> /var/log/setup-automation.log 2>&1
# ==============================================================================
resource "aws_s3_object" "automation_setup" {
  bucket = "2team-terraform-state"
  key    = "onpre/setup-automation.sh"
  content = <<-SCRIPT
    #!/bin/bash
    set -euxo pipefail
    export DEBIAN_FRONTEND=noninteractive

    echo 'Acquire::ForceIPv4 "true";' > /etc/apt/apt.conf.d/99force-ipv4

    apt-get update -y
    apt-get upgrade -y --no-install-recommends
    timedatectl set-timezone Asia/Seoul

    snap install amazon-ssm-agent --classic 2>/dev/null || \
      apt-get install -y amazon-ssm-agent 2>/dev/null || true
    systemctl enable --now snap.amazon-ssm-agent.amazon-ssm-agent 2>/dev/null || \
      systemctl enable --now amazon-ssm-agent 2>/dev/null || true

    apt-get install -y curl wget unzip jq net-tools git

    # universe 저장소 활성화
    add-apt-repository universe -y
    apt-get update -y

    # Python 생태계 + Ansible (apt 설치 — pip3 PATH 문제 우회)
    apt-get install -y python3 python3-pip python3-venv python3-dev \
      libssl-dev libffi-dev \
      python3-netaddr python3-jinja2 python3-ruamel.yaml
    add-apt-repository --yes --update ppa:ansible/ansible
    apt-get install -y ansible

    # Docker
    install -m 0755 -d /etc/apt/keyrings
    curl -fsSL https://download.docker.com/linux/ubuntu/gpg \
      -o /etc/apt/keyrings/docker.asc
    chmod a+r /etc/apt/keyrings/docker.asc
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] \
      https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" \
      > /etc/apt/sources.list.d/docker.list
    apt-get update -y
    apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin
    systemctl enable --now docker
    usermod -aG docker ubuntu

    # kubectl
    KUBECTL_VERSION=$(curl -fsSL https://dl.k8s.io/release/stable.txt)
    curl -fsSL "https://dl.k8s.io/release/$KUBECTL_VERSION/bin/linux/amd64/kubectl" \
      -o /usr/local/bin/kubectl
    chmod +x /usr/local/bin/kubectl

    # Helm
    curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash

    # ArgoCD CLI
    ARGOCD_VERSION="2.9.0"
    curl -fsSL "https://github.com/argoproj/argo-cd/releases/download/v$ARGOCD_VERSION/argocd-linux-amd64" \
      -o /usr/local/bin/argocd
    chmod +x /usr/local/bin/argocd

    # Terraform
    wget -O- https://apt.releases.hashicorp.com/gpg | gpg --dearmor -o /usr/share/keyrings/hashicorp-archive-keyring.gpg
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/hashicorp-archive-keyring.gpg] \
      https://apt.releases.hashicorp.com $(. /etc/os-release && echo "$VERSION_CODENAME") main" \
      > /etc/apt/sources.list.d/hashicorp.list
    apt-get update -y
    apt-get install -y terraform

    # EKS kubeconfig 등록
    # userdata는 부팅 1회만 실행 → cloud를 나중에 apply해도 재실행 안 됨
    # 스크립트를 만들어두고 cron으로 5분마다 재시도 → EKS 생성 후 자동 등록
    cat > /usr/local/bin/eks-kubeconfig-sync.sh << 'EKSEOF'
#!/bin/bash
CLUSTER="${var.eks_cluster_name}"
REGION="${var.eks_cluster_region}"
LOGFILE="/var/log/eks-kubeconfig-sync.log"

# 이미 등록된 경우 skip
kubectl config get-contexts cloud-cluster &>/dev/null && exit 0

# EKS 클러스터 미존재 시 skip (silent)
aws eks describe-cluster --name "$CLUSTER" --region "$REGION" &>/dev/null || exit 0

# root 및 ubuntu 유저 모두 등록
aws eks update-kubeconfig --name "$CLUSTER" --region "$REGION" --alias cloud-cluster
sudo -u ubuntu aws eks update-kubeconfig --name "$CLUSTER" --region "$REGION" --alias cloud-cluster

echo "[$(date '+%Y-%m-%d %H:%M:%S')] cloud-cluster kubeconfig 등록 완료" >> "$LOGFILE"
EKSEOF
    chmod +x /usr/local/bin/eks-kubeconfig-sync.sh

    # 5분마다 재시도 (등록 완료 후에는 자동 skip)
    echo "*/5 * * * * root /usr/local/bin/eks-kubeconfig-sync.sh" \
      > /etc/cron.d/eks-kubeconfig-sync
    chmod 644 /etc/cron.d/eks-kubeconfig-sync

    # 부팅 시점에도 1회 시도
    /usr/local/bin/eks-kubeconfig-sync.sh || true

    # ECR 인증 (실패 허용)
    aws ecr get-login-password --region ${var.eks_cluster_region} \
      | docker login --username AWS \
      --password-stdin ${data.aws_caller_identity.current.account_id}.dkr.ecr.${var.eks_cluster_region}.amazonaws.com || true
    sudo -u ubuntu bash -c 'aws ecr get-login-password --region ${var.eks_cluster_region} \
      | docker login --username AWS \
      --password-stdin ${data.aws_caller_identity.current.account_id}.dkr.ecr.${var.eks_cluster_region}.amazonaws.com' || true

    # ECR 인증 자동 갱신 cronjob
    echo "0 */11 * * * ubuntu aws ecr get-login-password --region ${var.eks_cluster_region} | docker login --username AWS --password-stdin ${data.aws_caller_identity.current.account_id}.dkr.ecr.${var.eks_cluster_region}.amazonaws.com" \
      > /etc/cron.d/ecr-login
    chmod 644 /etc/cron.d/ecr-login

    # kubectl 컨텍스트 전환 alias
    cat >> /home/ubuntu/.bashrc << 'BASHRC'

# ── kubectl 컨텍스트 전환 ──────────────────────────────────
function k-cloud {
  kubectl config use-context cloud-cluster
  echo "→ 클라우드 EKS 클러스터"
  [ $# -gt 0 ] && kubectl "$@"
}
function k-onpre {
  kubectl config use-context kubernetes-admin@cluster.local
  echo "→ 온프레미스 K8s 클러스터"
  [ $# -gt 0 ] && kubectl "$@"
}
alias k-ctx='kubectl config get-contexts'
BASHRC
    chown ubuntu:ubuntu /home/ubuntu/.bashrc

    # Ansible 작업 공간
    mkdir -p /home/ubuntu/.ansible/tmp
    chown -R ubuntu:ubuntu /home/ubuntu/.ansible

    # Ansible 컬렉션 설치 (community.aws, amazon.aws)
    ansible-galaxy collection install community.aws amazon.aws --upgrade || true
    sudo -u ubuntu ansible-galaxy collection install community.aws amazon.aws --upgrade || true

    # GitHub Actions Self-Hosted Runner
    RUNNER_VERSION=$(curl -fsSL https://api.github.com/repos/actions/runner/releases/latest \
      | jq -r '.tag_name' | sed 's/v//')
    mkdir -p /home/ubuntu/actions-runner
    curl -fsSL \
      "https://github.com/actions/runner/releases/download/v$RUNNER_VERSION/actions-runner-linux-x64-$RUNNER_VERSION.tar.gz" \
      -o /home/ubuntu/actions-runner/actions-runner.tar.gz
    tar xzf /home/ubuntu/actions-runner/actions-runner.tar.gz -C /home/ubuntu/actions-runner
    rm /home/ubuntu/actions-runner/actions-runner.tar.gz
    chown -R ubuntu:ubuntu /home/ubuntu/actions-runner

    # 레포 클론 (PAT 인증)
    git clone https://${var.github_token}@github.com/2Team-Sessac/2TEAM-Infra.git /home/ubuntu/2TEAM-Infra
    chown -R ubuntu:ubuntu /home/ubuntu/2TEAM-Infra

    # 다른 서버 부팅 완료 대기 (5분)
    echo "[$(date)] 다른 서버 부팅 대기 중 (5분)..." >> /var/log/ansible-deploy.log
    sleep 300

    # S3에서 최신 인벤토리 다운로드
    echo "[$(date)] S3에서 hosts.ini 다운로드 중..." >> /var/log/ansible-deploy.log
    aws s3 cp s3://2team-terraform-state/onpre/hosts.ini \
      /home/ubuntu/2TEAM-Infra/ansible/inventory/hosts.ini
    chown ubuntu:ubuntu /home/ubuntu/2TEAM-Infra/ansible/inventory/hosts.ini

    echo "[$(date)] S3에서 kubespray-hosts.yaml 다운로드 중..." >> /var/log/ansible-deploy.log
    aws s3 cp s3://2team-terraform-state/onpre/kubespray-hosts.yaml \
      /home/ubuntu/2TEAM-Infra/k8s/cluster/kubespray-hosts.yaml
    chown ubuntu:ubuntu /home/ubuntu/2TEAM-Infra/k8s/cluster/kubespray-hosts.yaml

    # Ansible 플레이북 실행
    echo "[$(date)] Ansible 플레이북 시작..." >> /var/log/ansible-deploy.log
    sudo -u ubuntu bash -c "
      cd /home/ubuntu/2TEAM-Infra/ansible
      ansible-playbook -i inventory/hosts.ini site.yml -v
    " >> /var/log/ansible-deploy.log 2>&1

    echo "[$(date)] Ansible 플레이북 완료." >> /var/log/ansible-deploy.log
  SCRIPT
}

# hosts.ini를 S3에도 업로드 — 팀원 공유 및 Control Plane 자동 다운로드용
# Control Plane에서 사용:
#   aws s3 cp s3://2team-terraform-state/onpre/hosts.ini \
#     ~/2TEAM-Infra/ansible/inventory/hosts.ini
resource "aws_s3_object" "ansible_inventory" {
  bucket  = "2team-terraform-state"
  key     = "onpre/hosts.ini"
  content = local_file.ansible_inventory.content
}

# ==============================================================================
# Kubespray Hosts 자동 생성
#
# 목적:
#   terraform apply 실행 시 실제 인스턴스 IP로 k8s/cluster/kubespray-hosts.yaml 갱신.
#   기존 kubespray-hosts.yaml은 IP가 하드코딩되어 있어서
#   terraform destroy/apply 반복 시마다 IP가 바뀌면 수동으로 수정해야 했음.
#   이 리소스를 추가하면 terraform apply 한 번으로 자동 갱신됨.
#
# 연관 리소스:
#   - aws_instance.automation → K8s Control Plane (master)
#   - aws_instance.app[0]    → K8s Worker Node 1
#   - aws_instance.app[1]    → K8s Worker Node 2
#
# 생성 위치:
#   k8s/cluster/kubespray-hosts.yaml
#   (기존 정적 파일을 이 리소스가 덮어씀)
#
# 주의:
#   terraform destroy 시 이 파일도 삭제됨.
#   kubespray 실행 전에 반드시 terraform apply가 먼저 완료되어야 함.
# ==============================================================================
# kubespray-hosts.yaml을 S3에도 업로드 — 팀원 공유 및 Control Plane 자동 다운로드용
# Control Plane에서 사용:
#   aws s3 cp s3://2team-terraform-state/onpre/kubespray-hosts.yaml \
#     ~/2TEAM-Infra/k8s/cluster/kubespray-hosts.yaml
resource "aws_s3_object" "kubespray_hosts" {
  bucket  = "2team-terraform-state"
  key     = "onpre/kubespray-hosts.yaml"
  content = local_file.kubespray_hosts.content
}

resource "local_file" "kubespray_hosts" {
  filename        = "${path.module}/../k8s/cluster/kubespray-hosts.yaml"
  file_permission = "0644"

  content = <<-YAML
    all:
      hosts:
        master:
          # automation 인스턴스 = K8s Control Plane
          # Ansible + Kubespray 실행 서버이자 K8s API 서버
          ansible_host: ${aws_instance.automation.private_ip}
          ip: ${aws_instance.automation.private_ip}
          access_ip: ${aws_instance.automation.private_ip}
          ansible_user: ubuntu
        worker1:
          # app[0] 인스턴스 = K8s Worker Node 1 (AZ-a)
          # frontend / backend 파드가 스케줄링되는 노드
          ansible_host: ${aws_instance.app[0].private_ip}
          ip: ${aws_instance.app[0].private_ip}
          access_ip: ${aws_instance.app[0].private_ip}
          ansible_user: ubuntu
        worker2:
          # app[1] 인스턴스 = K8s Worker Node 2 (AZ-c)
          # topologySpreadConstraints maxSkew:2 로 파드 분산 배치
          ansible_host: ${aws_instance.app[1].private_ip}
          ip: ${aws_instance.app[1].private_ip}
          access_ip: ${aws_instance.app[1].private_ip}
          ansible_user: ubuntu
        monitoring:
          # monitoring 인스턴스 = K8s Worker Node (모니터링 전용)
          # Prometheus / Grafana / Loki 파드 전용 노드
          # NoSchedule taint로 일반 파드 스케줄링 차단
          ansible_host: ${aws_instance.monitoring.private_ip}
          ip: ${aws_instance.monitoring.private_ip}
          access_ip: ${aws_instance.monitoring.private_ip}
          ansible_user: ubuntu
          node_labels:
            node-role.kubernetes.io/monitoring: "true"
          node_taints:
            - "dedicated=monitoring:NoSchedule"
      children:
        kube_control_plane:
          hosts:
            master:
        kube_node:
          hosts:
            worker1:
            worker2:
            monitoring:
        etcd:
          hosts:
            master:
        k8s_cluster:
          children:
            kube_control_plane:
            kube_node:
        calico_rr:
          hosts: {}
  YAML
}

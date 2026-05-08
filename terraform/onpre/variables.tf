# ==============================================================================
# variables.tf
# Project  : Hybrid Cloud DR - Bare-Metal PoC (B2G)
# Purpose  : 중앙화된 변수 정의 (리소스 파일에 하드코딩 금지)
# ==============================================================================

# ------------------------------------------------------------------------------
# GitHub
# ------------------------------------------------------------------------------
variable "github_token" {
  description = "GitHub Personal Access Token (repo scope) — git clone 인증용. apply 시 -var='github_token=ghp_...' 로 전달."
  type        = string
  sensitive   = true
}

# ------------------------------------------------------------------------------
# 일반 / 태그
# ------------------------------------------------------------------------------
variable "project" {
  description = "모든 리소스 태그에 적용되는 프로젝트 식별자."
  type        = string
  default     = "Hybrid-Cloud-DR"
}

variable "environment" {
  description = "배포 환경 레이블."
  type        = string
  default     = "OnPrem-10Node-PoC"
}

variable "aws_region" {
  description = "리소스가 프로비저닝되는 AWS 리전."
  type        = string
  default     = "ap-northeast-1" # 도쿄
}

# ------------------------------------------------------------------------------
# VPC / 네트워크
# ------------------------------------------------------------------------------
variable "vpc_cidr" {
  description = "온프레미스 시뮬레이션 VPC의 기본 CIDR 블록."
  type        = string
  default     = "10.0.0.0/16"
}

variable "vpc_secondary_cidr" {
  description = "컨트롤 플레인 주소 지정을 위해 VPC에 추가되는 보조 CIDR 블록."
  type        = string
  default     = "10.10.0.0/16"
}

# ------------------------------------------------------------------------------
# 레이어 1 – 퍼블릭 서브넷 (IGW)
# 배스천: 관리자 점프 호스트, 프록시: HAProxy DMZ (둘 다 IGW를 통해 라우팅)
# ------------------------------------------------------------------------------
variable "bastion_subnet_cidr" {
  description = "배스천 (관리자 점프 호스트) 퍼블릭 서브넷 CIDR – 레이어 1."
  type        = string
  default     = "10.0.2.0/24"
}

variable "proxy_a_subnet_cidr" {
  description = "프록시 (HAProxy/Keepalived) 퍼블릭 서브넷 AZ-a CIDR – 레이어 1 DMZ."
  type        = string
  default     = "10.0.1.0/24"
}

variable "proxy_c_subnet_cidr" {
  description = "프록시 (HAProxy/Keepalived) 퍼블릭 서브넷 AZ-c CIDR – 레이어 1 DMZ HA."
  type        = string
  default     = "10.0.3.0/24"
}

# ------------------------------------------------------------------------------
# 레이어 2–5 – 프라이빗 서브넷 (NAT 게이트웨이)
# ------------------------------------------------------------------------------
variable "app_subnet_cidr" {
  description = "앱 (K8s 워커) 프라이빗 서브넷 AZ-a CIDR – 레이어 2."
  type        = string
  default     = "10.0.10.0/24"
}

variable "app_c_subnet_cidr" {
  description = "앱 (K8s 워커) 프라이빗 서브넷 AZ-c CIDR – 레이어 2 HA."
  type        = string
  default     = "10.0.11.0/24"
}

variable "db_a_subnet_cidr" {
  description = "데이터베이스 (PostgreSQL 액티브) 프라이빗 서브넷 AZ-a CIDR – 레이어 3."
  type        = string
  default     = "10.0.20.0/24"
}

variable "db_c_subnet_cidr" {
  description = "데이터베이스 (PostgreSQL 스탠바이) 프라이빗 서브넷 AZ-c CIDR – 레이어 3 HA."
  type        = string
  default     = "10.0.21.0/24"
}

variable "storage_subnet_cidr" {
  description = "NFS 스토리지 프라이빗 서브넷 CIDR – 레이어 4."
  type        = string
  default     = "10.0.40.0/24"
}

# ------------------------------------------------------------------------------
# 레이어 6 – 관리 및 자동화 영역 (전용, 격리)
# 참고: 이 서브넷에는 기본 경로가 없습니다 (IGW 없음, NAT 없음).
#       모든 트래픽은 엄격히 VPC 내부로 제한됩니다. 자동화 서버는
#       보안 그룹 규칙을 통해서만 VPC 내 다른 계층에 접근합니다.
# ------------------------------------------------------------------------------
variable "management_subnet_cidr" {
  description = "관리 및 자동화 영역 CIDR – 레이어 6. 기본값은 격리 (NAT 없음). management_bootstrap=true 시 패키지 설치를 위해 NAT 경유 인터넷 이그레스 허용."
  type        = string
  default     = "10.0.50.0/24"
}

# ------------------------------------------------------------------------------
# 부트스트랩 제어 – 관리 영역 격리 vs. 초기 프로비저닝
#
# 온프레미스 프로비저닝 워크플로우:
#   1단계: terraform apply -var="management_bootstrap=true"
#          └── management RT에 NAT 경로 추가 → userdata가 패키지 설치 완료
#   2단계: terraform apply
#          └── management RT에서 NAT 경로 제거 → 격리 환경 복원 (온프레미스 시뮬레이션)
# ------------------------------------------------------------------------------
variable "management_bootstrap" {
  description = "true이면 management RT에 NAT 경로를 추가하여 초기 패키지 설치를 허용합니다. false(기본값)이면 NAT 경로가 없는 완전 격리 환경으로 운영됩니다."
  type        = bool
  default     = false
}

# ------------------------------------------------------------------------------
# 미래 확장 – 컨트롤 플레인 예약 (보조 CIDR)
# ------------------------------------------------------------------------------
variable "control_plane_subnet_cidr" {
  description = "컨트롤 플레인 서브넷 CIDR (OpenStack 컨트롤러 – 네트워크만, 향후 사용)."
  type        = string
  default     = "10.10.0.0/24"
}

# ------------------------------------------------------------------------------
# 가용 영역
# ------------------------------------------------------------------------------
variable "az_primary" {
  description = "기본 가용 영역."
  type        = string
  default     = "ap-northeast-1a"
}

variable "az_secondary" {
  description = "보조 가용 영역 (HA 쌍에 사용)."
  type        = string
  default     = "ap-northeast-1c"
}

# ------------------------------------------------------------------------------
# 보안
# ------------------------------------------------------------------------------
variable "admin_ssh_cidrs" {
  description = "배스천에 SSH 접속이 허용된 관리자 CIDR 목록. 중요: 적용 전 실제 관리자 IP로 교체하세요."
  type        = list(string)
  default     = ["211.34.202.232/32"]
}

# ------------------------------------------------------------------------------
# EC2 인스턴스 유형
# 현실적인 PoC 워크로드에 맞게 크기 조정 – 의도적으로 프리 티어 초과.
#
#   배스천       t3.micro   – SSH 점프 호스트 전용, 최소 사양
#   프록시       t3.medium  – HAProxy 리버스 프록시 + Keepalived VRRP (2 vCPU / 4 GB)
#   앱 (K8s)    t3.xlarge  – Java Spring Boot 파드 + Docker 엔진 (4 vCPU / 16 GB)
#   DB           t3.large   – PostgreSQL 스트리밍 레플리케이션 (2 vCPU / 8 GB)
#   스토리지     t3.medium  – NFS 커널 서버 (2 vCPU / 4 GB)
#   모니터링     t3.large   – Prometheus TSDB + Grafana (2 vCPU / 8 GB)
#   자동화       t3.large   – Ansible 컨트롤 노드 + Kubespray (2 vCPU / 8 GB)
# ------------------------------------------------------------------------------
variable "bastion_instance_type" {
  description = "배스천 호스트의 EC2 인스턴스 유형."
  type        = string
  default     = "t3.micro"
}

variable "proxy_instance_type" {
  description = "HAProxy/Keepalived 프록시 서버의 EC2 인스턴스 유형."
  type        = string
  default     = "t3.medium"
}

variable "app_instance_type" {
  description = "K8s 워커 노드 (Java Spring Boot + Docker)의 EC2 인스턴스 유형."
  type        = string
  default     = "t3.xlarge"
}

variable "db_instance_type" {
  description = "PostgreSQL HA 클러스터 노드의 EC2 인스턴스 유형."
  type        = string
  default     = "t3.large"
}

variable "storage_instance_type" {
  description = "NFS 스토리지 서버의 EC2 인스턴스 유형."
  type        = string
  default     = "t3.medium"
}

variable "monitoring_instance_type" {
  description = "모니터링 서버 (Prometheus/Grafana)의 EC2 인스턴스 유형 – 관리 영역."
  type        = string
  default     = "t3.large"
}

variable "automation_instance_type" {
  description = "자동화 및 제어 서버 (Ansible/Kubespray)의 EC2 인스턴스 유형 – 관리 영역."
  type        = string
  default     = "t3.large"
}

# ------------------------------------------------------------------------------
# AMI
# ------------------------------------------------------------------------------
variable "ami_id" {
  description = "기본 AMI ID – Ubuntu 22.04 LTS (Jammy). 적용 전 리전의 최신 AMI ID를 확인하세요."
  type        = string
  default     = "ami-0e467ee8344baec9e" # Ubuntu 22.04 LTS ap-northeast-1 (도쿄)
}

# ------------------------------------------------------------------------------
# 키 페어
# ------------------------------------------------------------------------------
variable "key_pair_name" {
  description = "SSH 접속에 사용할 기존 EC2 키 페어 이름."
  type        = string
  default     = "hybrid-cloud-dr-key"
}

# ------------------------------------------------------------------------------
# EBS 루트 볼륨 크기 (GiB)
# ------------------------------------------------------------------------------
variable "bastion_root_volume_size" {
  description = "배스천 호스트의 루트 EBS 볼륨 크기 (GiB)."
  type        = number
  default     = 20
}

variable "proxy_root_volume_size" {
  description = "프록시 서버의 루트 EBS 볼륨 크기 (GiB)."
  type        = number
  default     = 30
}

variable "app_root_volume_size" {
  description = "앱 (K8s 워커) 서버의 루트 EBS 볼륨 크기 (GiB)."
  type        = number
  default     = 50
}

variable "db_root_volume_size" {
  description = "DB 서버의 루트 EBS 볼륨 크기 (GiB)."
  type        = number
  default     = 50
}

variable "storage_root_volume_size" {
  description = "스토리지 서버의 루트 EBS 볼륨 크기 (GiB)."
  type        = number
  default     = 30
}

variable "monitoring_root_volume_size" {
  description = "모니터링 서버의 루트 EBS 볼륨 크기 (GiB)."
  type        = number
  default     = 30
}

variable "automation_root_volume_size" {
  description = "자동화 및 제어 서버의 루트 EBS 볼륨 크기 (GiB)."
  type        = number
  default     = 30
}

# ------------------------------------------------------------------------------
# EBS 데이터 볼륨 크기 (GiB) – 영구 워크로드 데이터용 보조 볼륨
# ------------------------------------------------------------------------------
variable "db_data_volume_size" {
  description = "PostgreSQL 데이터 디렉터리용 데이터 EBS 볼륨 크기 (GiB) (/dev/sdb)."
  type        = number
  default     = 50
}

variable "storage_nfs_volume_size" {
  description = "스토리지 서버 NFS 내보내기용 EBS 볼륨 크기 (GiB) (/dev/sdb)."
  type        = number
  default     = 100
}

variable "monitoring_data_volume_size" {
  description = "Prometheus TSDB + Grafana용 데이터 EBS 볼륨 크기 (GiB) (/dev/sdb)."
  type        = number
  default     = 50
}

variable "automation_data_volume_size" {
  description = "Ansible 롤 + Kubespray 아티팩트용 데이터 EBS 볼륨 크기 (GiB) (/dev/sdb)."
  type        = number
  default     = 50
}

# ------------------------------------------------------------------------------
# 클라우드 연동 (cloud terraform output 값)
# ------------------------------------------------------------------------------
variable "eks_cluster_name" {
  description = "서울 EKS 클러스터 이름 (cloud terraform output eks_cluster_name)."
  type        = string
  default     = "hometax-eks-prod"
}

variable "eks_cluster_region" {
  description = "서울 EKS 클러스터 리전."
  type        = string
  default     = "ap-northeast-2"
}

variable "seoul_vpc_cidr" {
  description = "서울 클라우드 VPC CIDR (Peering 라우팅 대상)."
  type        = string
  default     = "172.20.0.0/16"
}


# ==============================================================================
# outputs.tf
# Project  : Hybrid Cloud DR - Bare-Metal PoC (B2G)
# Purpose  : Expose key resource identifiers for downstream use / verification
# ==============================================================================

# ==============================================================================
# VPC & Networking
# ==============================================================================
output "vpc_id" {
  description = "ID of the simulated on-premises VPC."
  value       = aws_vpc.main.id
}

output "vpc_cidr" {
  description = "Primary CIDR block of the VPC."
  value       = aws_vpc.main.cidr_block
}

output "igw_id" {
  description = "ID of the Internet Gateway."
  value       = aws_internet_gateway.igw.id
}

output "nat_gateway_id" {
  description = "ID of the NAT Gateway (outbound for private subnets)."
  value       = aws_nat_gateway.nat.id
}

output "nat_eip_public_ip" {
  description = "Public IP of the NAT Gateway EIP."
  value       = aws_eip.nat.public_ip
}

output "proxy_vip_public_ip" {
  description = "Public IP of the Proxy VIP EIP (simulated Keepalived VIP – currently associated to proxy[0])."
  value       = aws_eip.proxy_vip.public_ip
}

# ==============================================================================
# Subnet IDs (6-Layer Architecture)
# ==============================================================================
output "subnet_ids" {
  description = "Map of all subnet names to their IDs (6-layer separation)."
  value = {
    # Layer 1 – Public
    bastion_a = aws_subnet.bastion_a.id
    proxy_a   = aws_subnet.proxy_a.id
    proxy_c   = aws_subnet.proxy_c.id
    # Layer 2–4 – Private
    app_a     = aws_subnet.app_a.id
    app_c     = aws_subnet.app_c.id
    db_a      = aws_subnet.db_a.id
    db_c      = aws_subnet.db_c.id
    storage_a = aws_subnet.storage_a.id
    # Layer 6 – Management Zone (isolated)
    management_a = aws_subnet.management_a.id
    # Future – Control Plane
    control_plane_a = aws_subnet.control_plane_a.id
  }
}

output "management_subnet_id" {
  description = "ID of the Management & Automation Zone subnet (Layer 6 – isolated, VPC-local only)."
  value       = aws_subnet.management_a.id
}

# ==============================================================================
# Route Table IDs
# ==============================================================================
output "route_table_ids" {
  description = "Route table IDs per tier."
  value = {
    public     = aws_route_table.public.id
    private    = aws_route_table.private.id
    management = aws_route_table.management.id # VPC-local only – no default route
  }
}

# ==============================================================================
# Security Group IDs
# ==============================================================================
output "security_group_ids" {
  description = "Map of all security group names to their IDs."
  value = {
    bastion    = aws_security_group.bastion.id
    proxy      = aws_security_group.proxy.id
    app        = aws_security_group.app.id
    db         = aws_security_group.db.id
    storage    = aws_security_group.storage.id
    monitoring = aws_security_group.monitoring.id # Management Zone
    automation = aws_security_group.automation.id # Management Zone
  }
}

# ==============================================================================
# EC2 – Bastion
# ==============================================================================
output "bastion_instance_id" {
  description = "Instance ID of the Bastion host."
  value       = aws_instance.bastion.id
}

output "bastion_public_ip" {
  description = "Elastic (public) IP of the Bastion host."
  value       = aws_eip.bastion.public_ip
}

output "bastion_private_ip" {
  description = "Private IP of the Bastion host."
  value       = aws_instance.bastion.private_ip
}

# ==============================================================================
# EC2 – Proxy (HAProxy / Keepalived)
# ==============================================================================
output "proxy_instance_ids" {
  description = "Instance IDs of Proxy servers (index 0 = Primary/VIP, index 1 = Standby)."
  value       = aws_instance.proxy[*].id
}

output "proxy_private_ips" {
  description = "Private IPs of Proxy servers."
  value       = aws_instance.proxy[*].private_ip
}

# ==============================================================================
# EC2 – App (K8s Workers)
#
# [활용처]
#   - k8s/cluster/kubespray-hosts.yaml → worker1, worker2 ansible_host 값
#     (local_file.kubespray_hosts 리소스가 terraform apply 시 자동 갱신)
#   - ansible/inventory/hosts.ini      → [app] 그룹 자동 갱신
# ==============================================================================
output "app_instance_ids" {
  description = "Instance IDs of K8s Worker Node servers."
  value       = aws_instance.app[*].id
}

output "app_private_ips" {
  description = "Private IPs of K8s Worker Node servers. ([0]=worker1 AZ-a, [1]=worker2 AZ-c)"
  value       = aws_instance.app[*].private_ip
}

# ==============================================================================
# EC2 – Database (PostgreSQL HA)
#
# [활용처]
#   - ansible/group_vars/all.yml → db_primary_ip 값과 일치해야 함
#   - k8s/charts/hometax/values.yaml → db.host 값과 일치해야 함
#   - k8s/prod/configmap-onprem.yaml → DB_HOST 값과 일치해야 함
# ==============================================================================
output "db_instance_ids" {
  description = "Instance IDs of DB servers (index 0 = Active, index 1 = Standby)."
  value       = aws_instance.db[*].id
}

output "db_private_ips" {
  description = "Private IPs of DB servers. ([0]=Primary AZ-a, [1]=Standby AZ-c)"
  value       = aws_instance.db[*].private_ip
}

output "db_primary_private_ip" {
  description = "Primary DB 서버 IP (DMS 소스 엔드포인트 자동 주입용)"
  value       = aws_instance.db[0].private_ip
}

# ==============================================================================
# EC2 – Storage (NFS + Harbor)
#
# [활용처]
#   - ansible/group_vars/web.yml → harbor_ip, nfs 서버 IP
#   - k8s/charts/hometax/values.yaml → nfs.server, frontend/backend 이미지 repository
#   - k8s/charts/hometax/values.yaml → imagePullSecret 서버 주소
#   - ansible/templates/harbor.yml.j2 → hostname 값
#   - ansible/templates/daemon.json.j2 → insecure-registries 값
#
# [주의]
#   storage IP가 바뀌면 위 파일들의 IP도 같이 변경해줘야 함
#   → 추후 Terraform output으로 자동 갱신하는 스크립트 추가 예정
# ==============================================================================
output "storage_instance_id" {
  description = "Instance ID of the NFS Storage server."
  value       = aws_instance.storage.id
}

output "storage_private_ip" {
  description = "Private IP of the NFS + Harbor server. (values.yaml의 nfs.server, harbor_ip와 일치해야 함)"
  value       = aws_instance.storage.private_ip
}

# ==============================================================================
# EC2 – Management Zone
# ==============================================================================
output "monitoring_instance_id" {
  description = "Instance ID of the Monitoring server (Management Zone)."
  value       = aws_instance.monitoring.id
}

output "monitoring_private_ip" {
  description = "Private IP of the Monitoring server (Management Zone – no public IP)."
  value       = aws_instance.monitoring.private_ip
}

# ------------------------------------------------------------------------------
# Automation (K8s Control Plane)
#
# [활용처]
#   - k8s/cluster/kubespray-hosts.yaml → master ansible_host 값
#     (local_file.kubespray_hosts 리소스가 terraform apply 시 자동 갱신)
#   - ansible/inventory/hosts.ini      → [automation], [kubernetes_master] 그룹 자동 갱신
#   - Self-hosted Runner 설치 대상 서버 (ansible/9_install-runner.yml)
#
# [확인 방법]
#   terraform output automation_private_ip
# ------------------------------------------------------------------------------
output "automation_role_name" {
  description = "automation EC2 IAM Role 이름 (cloud EKS access_entries 연동용)."
  value       = aws_iam_role.automation.name
}

output "automation_instance_id" {
  description = "Instance ID of the Automation & Control server (Management Zone)."
  value       = aws_instance.automation.id
}

output "automation_private_ip" {
  description = "Private IP of the Automation & Control server. (K8s Control Plane / kubespray-hosts.yaml master IP)"
  value       = aws_instance.automation.private_ip
}

# ==============================================================================
# Summary – connection guide for operators
# ==============================================================================
output "ssh_connection_guide" {
  description = "SSH access instructions for each tier via Bastion jump-host."
  value = {
    bastion    = "ssh -i <key>.pem ubuntu@${aws_eip.bastion.public_ip}"
    proxy_vip  = "Proxy VIP EIP: ${aws_eip.proxy_vip.public_ip} (HAProxy ingress endpoint)"
    jump_proxy = "ssh -J ubuntu@${aws_eip.bastion.public_ip} ubuntu@<proxy-private-ip>"
    jump_app   = "ssh -J ubuntu@${aws_eip.bastion.public_ip} ubuntu@<app-private-ip>"
    jump_db    = "ssh -J ubuntu@${aws_eip.bastion.public_ip} ubuntu@<db-private-ip>"
    jump_mgmt  = "ssh -J ubuntu@${aws_eip.bastion.public_ip} ubuntu@${aws_instance.monitoring.private_ip} (Monitoring)"
    grafana    = "ssh -L 3000:${aws_instance.monitoring.private_ip}:3000 ubuntu@${aws_eip.bastion.public_ip}  # then open http://localhost:3000"
  }
}

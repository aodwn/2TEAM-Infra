# ==============================================================================
# vpc.tf
# Project  : Hybrid Cloud DR - Bare-Metal PoC (B2G)
# Purpose  : VPC, Internet Gateway, Elastic IPs, NAT Gateway
# ==============================================================================

# ------------------------------------------------------------------------------
# VPC – simulated on-premises environment
# Primary CIDR  : 10.0.0.0/16  (all operational subnets)
# Secondary CIDR: 10.10.0.0/16 (control-plane reserved, added separately)
# ------------------------------------------------------------------------------
resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = {
    Name        = "${var.project}-vpc"
    Project     = var.project
    Environment = var.environment
    Role        = "SimulatedOnPremises"
  }
}

# Secondary CIDR association for the 10.10.0.0/16 control-plane space
resource "aws_vpc_ipv4_cidr_block_association" "secondary" {
  vpc_id     = aws_vpc.main.id
  cidr_block = var.vpc_secondary_cidr
}

# ------------------------------------------------------------------------------
# Internet Gateway (attached to public subnets only)
# ------------------------------------------------------------------------------
resource "aws_internet_gateway" "igw" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "${var.project}-igw"
    Role = "PublicEgress"
  }
}

# ------------------------------------------------------------------------------
# Elastic IP – NAT Gateway
# NAT is placed in the Proxy (proxy_a) public subnet to provide outbound
# internet access for all private subnets (package updates, etc.)
# ------------------------------------------------------------------------------
resource "aws_eip" "nat" {
  domain = "vpc"

  tags = {
    Name = "${var.project}-nat-eip"
    Role = "NATGatewayEIP"
  }

  depends_on = [aws_internet_gateway.igw]
}

# ------------------------------------------------------------------------------
# Elastic IP – Bastion Host
# Static public IP for admin SSH access to the jump-host.
# EIP association is handled in instances.tf after the Bastion EC2 is created.
# ------------------------------------------------------------------------------
resource "aws_eip" "bastion" {
  domain = "vpc"

  tags = {
    Name = "${var.project}-bastion-eip"
    Role = "BastionEIP"
  }

  depends_on = [aws_internet_gateway.igw]
}

# ------------------------------------------------------------------------------
# Elastic IP – Proxy VIP (HAProxy/Keepalived VIP Simulation)
# In a physical on-premises environment, Keepalived floats a single Virtual IP
# between HAProxy nodes. In AWS, VRRP/Gratuitous ARP is not supported, so this
# EIP is associated to the primary proxy node (proxy[0]) and can be manually
# re-associated to proxy[1] during a failover drill to simulate VIP migration.
# EIP association is handled in instances.tf.
# ------------------------------------------------------------------------------
resource "aws_eip" "proxy_vip" {
  domain = "vpc"

  tags = {
    Name = "${var.project}-proxy-vip-eip"
    Role = "ProxyVIP-KeepaliveSimulation"
    Note = "Re-associate to proxy[1] to simulate Keepalived VIP failover"
  }

  depends_on = [aws_internet_gateway.igw]
}

# ------------------------------------------------------------------------------
# NAT Gateway (placed in proxy_a public subnet)
# Private subnets route 0.0.0.0/0 here for outbound-only internet access.
# NOTE: Management Zone (management_a) does NOT route through this NAT –
#       that subnet's route table has no default route by design.
# ------------------------------------------------------------------------------
resource "aws_nat_gateway" "nat" {
  allocation_id = aws_eip.nat.id
  subnet_id     = aws_subnet.proxy_a.id

  tags = {
    Name = "${var.project}-nat-gw"
    Role = "PrivateSubnetEgress"
  }

  depends_on = [aws_internet_gateway.igw]
}

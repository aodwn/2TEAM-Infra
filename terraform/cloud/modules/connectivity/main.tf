# VGW: DX/VPN 모드에서만 생성 (C-05 fix: peering 모드에서는 충돌 방지)
resource "aws_vpn_gateway" "vgw" {
  count  = var.connectivity_mode != "peering" ? 1 : 0
  vpc_id = var.seoul_vpc_id
  tags = {
    Name = "hometax-vgw-prod"
  }
}

# Route Propagation: count를 az_count(정적 숫자)로 고정
# route_table_ids는 apply 후에야 알 수 있으나 count(개수)는 plan 시점에 알아야 함
# → AZ 수(3)를 변수로 고정해서 count에 사용, 실제 ID는 count.index로 참조
resource "aws_vpn_gateway_route_propagation" "private" {
  count          = var.connectivity_mode != "peering" ? var.private_route_table_count : 0
  vpn_gateway_id = aws_vpn_gateway.vgw[0].id
  route_table_id = var.private_route_table_ids[count.index]
}

resource "aws_vpn_gateway_route_propagation" "database" {
  count          = var.connectivity_mode != "peering" ? var.database_route_table_count : 0
  vpn_gateway_id = aws_vpn_gateway.vgw[0].id
  route_table_id = var.database_route_table_ids[count.index]
}

# VPN Mode Resources
resource "aws_customer_gateway" "cgw" {
  count      = var.connectivity_mode == "vpn" ? 1 : 0
  ip_address = var.onprem_public_ip
  bgp_asn    = 65000
  type       = "ipsec.1"
  tags = {
    Name = "hometax-cgw-tokyo-proxy"
  }
}

resource "aws_vpn_connection" "main" {
  count               = var.connectivity_mode == "vpn" ? 1 : 0
  vpn_gateway_id      = aws_vpn_gateway.vgw[0].id
  customer_gateway_id = aws_customer_gateway.cgw[0].id
  type                = "ipsec.1"
  static_routes_only  = true
  tags = {
    Name = "hometax-vpn-tokyo"
  }
}

resource "aws_vpn_connection_route" "primary" {
  count                  = var.connectivity_mode == "vpn" ? 1 : 0
  destination_cidr_block = var.onprem_cidr
  vpn_connection_id      = aws_vpn_connection.main[0].id
}

resource "aws_vpn_connection_route" "secondary" {
  count                  = var.connectivity_mode == "vpn" && var.onprem_cidr_secondary != "" ? 1 : 0
  destination_cidr_block = var.onprem_cidr_secondary
  vpn_connection_id      = aws_vpn_connection.main[0].id
}

# Peering Mode Resources
resource "aws_vpc_peering_connection" "to_onprem" {
  count       = var.connectivity_mode == "peering" ? 1 : 0
  vpc_id      = var.seoul_vpc_id
  peer_vpc_id = var.onprem_vpc_id
  peer_region = "ap-northeast-1"
  auto_accept = false

  tags = {
    Name = "hometax-peering-tokyo"
  }
}

resource "aws_route" "peering_private" {
  count                     = var.connectivity_mode == "peering" ? var.private_route_table_count : 0
  route_table_id            = var.private_route_table_ids[count.index]
  destination_cidr_block    = var.onprem_cidr
  vpc_peering_connection_id = aws_vpc_peering_connection.to_onprem[0].id
}

resource "aws_route" "peering_database" {
  count                     = var.connectivity_mode == "peering" ? var.database_route_table_count : 0
  route_table_id            = var.database_route_table_ids[count.index]
  destination_cidr_block    = var.onprem_cidr
  vpc_peering_connection_id = aws_vpc_peering_connection.to_onprem[0].id
}

resource "aws_route" "peering_secondary_private" {
  count                     = var.connectivity_mode == "peering" && var.onprem_cidr_secondary != "" ? var.private_route_table_count : 0
  route_table_id            = var.private_route_table_ids[count.index]
  destination_cidr_block    = var.onprem_cidr_secondary
  vpc_peering_connection_id = aws_vpc_peering_connection.to_onprem[0].id
}

resource "aws_route" "peering_secondary_database" {
  count                     = var.connectivity_mode == "peering" && var.onprem_cidr_secondary != "" ? var.database_route_table_count : 0
  route_table_id            = var.database_route_table_ids[count.index]
  destination_cidr_block    = var.onprem_cidr_secondary
  vpc_peering_connection_id = aws_vpc_peering_connection.to_onprem[0].id
}

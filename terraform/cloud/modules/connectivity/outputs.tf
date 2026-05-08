output "vgw_id" {
  description = "VGW ID (null in peering mode)"
  value       = try(aws_vpn_gateway.vgw[0].id, null)
}

output "vpn_connection_id" {
  description = "VPN Connection ID"
  value       = try(aws_vpn_connection.main[0].id, null)
}

output "peering_connection_id" {
  description = "VPC Peering Connection ID"
  value       = try(aws_vpc_peering_connection.to_onprem[0].id, null)
}

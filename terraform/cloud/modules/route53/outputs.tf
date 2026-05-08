output "private_zone_id" {
  value = aws_route53_zone.private.zone_id
}

output "public_onprem_health_check_id" {
  value = local.onprem_ip_set == 1 ? aws_route53_health_check.onprem_public[0].id : null
}

output "vpc_id" {
  value = module.vpc.vpc_id
}

output "private_subnets" {
  value = module.vpc.private_subnets
}

output "database_subnets" {
  value = module.vpc.database_subnets
}

output "public_subnets" {
  value = module.vpc.public_subnets
}

output "private_route_table_ids" {
  value = module.vpc.private_route_table_ids
}

output "database_route_table_ids" {
  value = module.vpc.database_route_table_ids
}

output "logs_bucket_name" {
  value = module.s3.logs_bucket_name
}

output "logs_bucket_arn" {
  value = module.s3.logs_bucket_arn
}

output "backup_bucket_name" {
  value = module.s3.backup_bucket_name
}

output "static_bucket_regional_domain_name" {
  value = module.s3.static_bucket_regional_domain_name
}

output "ecr_frontend_url" {
  value = module.ecr.frontend_repository_url
}

output "ecr_backend_url" {
  value = module.ecr.backend_repository_url
}

output "peering_connection_id" {
  value = module.connectivity.peering_connection_id
}

output "vpn_connection_id" {
  value = module.connectivity.vpn_connection_id
}

output "vgw_id" {
  value = module.connectivity.vgw_id
}
  output "harbor_replication_access_key_id" {                                                   
    description = "Access Key ID for Harbor ECR replication"                                    
    value       = module.ecr.harbor_replication_access_key_id
    sensitive   = true
  }

  output "harbor_replication_secret_access_key" {
    description = "Secret Access Key for Harbor ECR replication"
    value       = module.ecr.harbor_replication_secret_access_key
    sensitive   = true
  }

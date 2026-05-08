output "cluster_name" {
  description = "Name of the EKS cluster"
  value       = module.eks.cluster_name
}

output "cluster_endpoint" {
  description = "Endpoint of the EKS API server"
  value       = module.eks.cluster_endpoint
}

output "cluster_security_group_id" {
  description = "ID of the EKS cluster security group"
  value       = module.eks.cluster_security_group_id
}

output "nginx_nlb_arn" {
  description = "nginx ingress controller Internal NLB ARN for CloudFront VPC Origin"
  value       = data.aws_lb.ingress_nginx.arn
}

output "nginx_nlb_dns_name" {
  description = "nginx ingress controller Internal NLB DNS"
  value       = data.aws_lb.ingress_nginx.dns_name
}

output "nginx_nlb_sg_id" {
  description = "nginx NLB security group ID"
  value       = aws_security_group.nginx_nlb.id
}

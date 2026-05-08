locals {
  s3_origin_id    = "hometax-static-s3-origin"
  alb_origin_id   = "hometax-alb-origin"
  nginx_origin_id = "hometax-nginx-origin"
}

resource "aws_cloudfront_origin_access_control" "static" {
  name                              = "${var.project_name}-static-oac"
  description                       = "OAC for static S3 bucket"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

# nginx ingress Internal NLB VPC Origin
# 기존 alb VPC Origin(vo_0o8nLkcNBZ8G6a6u0y3rEm)은 distribution에서 분리 후 별도 삭제
resource "aws_cloudfront_vpc_origin" "nginx" {
  vpc_origin_endpoint_config {
    name                   = "${var.project_name}-nginx-nlb-vpc-origin"
    arn                    = var.nginx_nlb_arn
    http_port              = 80
    https_port             = 443
    origin_protocol_policy = "http-only"

    origin_ssl_protocols {
      items    = ["TLSv1.2"]
      quantity = 1
    }
  }
}

resource "aws_cloudfront_distribution" "main" {
  enabled         = true
  is_ipv6_enabled = true
  web_acl_id      = var.waf_web_acl_arn
  # H-08 fix: PriceClass_200 (아시아 포함, PriceClass_All 대비 비용 절감)
  price_class = "PriceClass_200"

  # S3 Static Origin
  origin {
    domain_name              = var.static_bucket_regional_domain_name
    origin_id                = local.s3_origin_id
    origin_access_control_id = aws_cloudfront_origin_access_control.static.id
  }

  # nginx ingress NLB Origin — VPC Origin으로 Internal NLB 직접 연결
  origin {
    domain_name = var.nginx_nlb_dns_name
    origin_id   = local.nginx_origin_id

    vpc_origin_config {
      vpc_origin_id            = aws_cloudfront_vpc_origin.nginx.id
      origin_keepalive_timeout = 5
      origin_read_timeout      = 30
    }
  }

  # Default: nginx ingress(EKS) — CloudFront 경유 트래픽은 EKS만 처리
  # 온프레미스 트래픽은 Route53에서 HAProxy로 직접 라우팅 (CloudFront 미경유)
  default_cache_behavior {
    allowed_methods  = ["DELETE", "GET", "HEAD", "OPTIONS", "PATCH", "POST", "PUT"]
    cached_methods   = ["GET", "HEAD"]
    target_origin_id = local.nginx_origin_id

    forwarded_values {
      query_string = true
      headers      = ["*"]
      cookies {
        forward = "all"
      }
    }
    viewer_protocol_policy = "redirect-to-https"
  }

  # /static/* → S3 버킷
  ordered_cache_behavior {
    path_pattern     = "/static/*"
    allowed_methods  = ["GET", "HEAD", "OPTIONS"]
    cached_methods   = ["GET", "HEAD"]
    target_origin_id = local.s3_origin_id

    forwarded_values {
      query_string = false
      cookies {
        forward = "none"
      }
    }
    viewer_protocol_policy = "redirect-to-https"
  }

  # M-04 fix: 502/503 → maintenance 페이지 (S3 정적 파일)
  custom_error_response {
    error_code            = 502
    response_code         = 503
    response_page_path    = "/maintenance.html"
    error_caching_min_ttl = 10
  }

  custom_error_response {
    error_code            = 503
    response_code         = 503
    response_page_path    = "/maintenance.html"
    error_caching_min_ttl = 10
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  aliases = var.domain_aliases

  viewer_certificate {
    cloudfront_default_certificate = length(var.domain_aliases) == 0
    acm_certificate_arn            = length(var.domain_aliases) > 0 ? var.acm_certificate_arn : null
    ssl_support_method             = length(var.domain_aliases) > 0 ? "sni-only" : null
    minimum_protocol_version       = length(var.domain_aliases) > 0 ? "TLSv1.2_2021" : null
  }
}

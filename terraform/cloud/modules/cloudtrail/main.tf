# M-07 fix: CloudTrail (멀티리전 감사 로그) + AWS Config (규정 준수 기록)
# CSAP 인증 필수 항목

data "aws_caller_identity" "current" {}

# ==============================================================================
# CloudTrail — 멀티리전, S3 저장, 관리 이벤트 + 데이터 이벤트
# ==============================================================================

resource "aws_cloudtrail" "main" {
  name                          = "${var.project_name}-cloudtrail"
  s3_bucket_name                = var.logs_bucket_name
  s3_key_prefix                 = "cloudtrail"
  include_global_service_events = true
  is_multi_region_trail         = true
  enable_log_file_validation    = true

  event_selector {
    read_write_type           = "All"
    include_management_events = true

    # S3 데이터 이벤트 (백업 버킷 감사)
    data_resource {
      type   = "AWS::S3::Object"
      values = ["arn:aws:s3:::${var.backup_bucket_name}/"]
    }
  }

  tags = {
    Name = "${var.project_name}-cloudtrail"
  }

  depends_on = [aws_s3_bucket_policy.cloudtrail]
}

# CloudTrail S3 버킷 정책
resource "aws_s3_bucket_policy" "cloudtrail" {
  bucket = var.logs_bucket_name

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      # ALB Access Log 쓰기 — 서울 리전 ELB 서비스 계정 (리전별 고정 ID)
      {
        Sid    = "ALBAccessLogs"
        Effect = "Allow"
        Principal = {
          AWS = "arn:aws:iam::600734575887:root"
        }
        Action   = "s3:PutObject"
        Resource = "arn:aws:s3:::${var.logs_bucket_name}/alb/*"
      },
      # CloudTrail 버킷 ACL 확인
      {
        Sid    = "AWSCloudTrailAclCheck"
        Effect = "Allow"
        Principal = {
          Service = "cloudtrail.amazonaws.com"
        }
        Action   = "s3:GetBucketAcl"
        Resource = "arn:aws:s3:::${var.logs_bucket_name}"
      },
      # CloudTrail 로그 쓰기
      {
        Sid    = "AWSCloudTrailWrite"
        Effect = "Allow"
        Principal = {
          Service = "cloudtrail.amazonaws.com"
        }
        Action   = "s3:PutObject"
        Resource = "arn:aws:s3:::${var.logs_bucket_name}/cloudtrail/AWSLogs/${data.aws_caller_identity.current.account_id}/*"
        Condition = {
          StringEquals = {
            "s3:x-amz-acl" = "bucket-owner-full-control"
          }
        }
      },
      # AWS Config 버킷 ACL 확인
      {
        Sid    = "AWSConfigBucketPermissionsCheck"
        Effect = "Allow"
        Principal = {
          Service = "config.amazonaws.com"
        }
        Action   = "s3:GetBucketAcl"
        Resource = "arn:aws:s3:::${var.logs_bucket_name}"
      },
      # AWS Config 로그 쓰기
      {
        Sid    = "AWSConfigWrite"
        Effect = "Allow"
        Principal = {
          Service = "config.amazonaws.com"
        }
        Action   = "s3:PutObject"
        Resource = "arn:aws:s3:::${var.logs_bucket_name}/aws-config/AWSLogs/${data.aws_caller_identity.current.account_id}/*"
        Condition = {
          StringEquals = {
            "s3:x-amz-acl" = "bucket-owner-full-control"
          }
        }
      }
    ]
  })
}

# ==============================================================================
# AWS Config — 리소스 구성 변경 기록 (CSAP 규정 준수)
# ==============================================================================

resource "aws_iam_role" "config" {
  name = "${var.project_name}-config-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRole"
      Effect = "Allow"
      Principal = {
        Service = "config.amazonaws.com"
      }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "config" {
  role       = aws_iam_role.config.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWS_ConfigRole"
}

resource "aws_config_configuration_recorder" "main" {
  name     = "${var.project_name}-config-recorder"
  role_arn = aws_iam_role.config.arn

  recording_group {
    all_supported                 = true
    include_global_resource_types = true
  }
}

resource "aws_config_delivery_channel" "main" {
  name           = "${var.project_name}-config-channel"
  s3_bucket_name = var.logs_bucket_name
  s3_key_prefix  = "aws-config"

  depends_on = [aws_config_configuration_recorder.main]
}

resource "aws_config_configuration_recorder_status" "main" {
  name       = aws_config_configuration_recorder.main.name
  is_enabled = true

  depends_on = [aws_config_delivery_channel.main]
}

# Config 규칙: 암호화되지 않은 S3 버킷 감지
resource "aws_config_config_rule" "s3_bucket_encrypted" {
  name = "${var.project_name}-s3-server-side-encryption-enabled"

  source {
    owner             = "AWS"
    source_identifier = "S3_BUCKET_SERVER_SIDE_ENCRYPTION_ENABLED"
  }

  depends_on = [aws_config_configuration_recorder_status.main]
}

# Config 규칙: RDS 암호화 여부 감지
resource "aws_config_config_rule" "rds_encrypted" {
  name = "${var.project_name}-rds-storage-encrypted"

  source {
    owner             = "AWS"
    source_identifier = "RDS_STORAGE_ENCRYPTED"
  }

  depends_on = [aws_config_configuration_recorder_status.main]
}

# Config 규칙: 루트 계정 MFA 감지
resource "aws_config_config_rule" "root_mfa" {
  name = "${var.project_name}-root-account-mfa-enabled"

  source {
    owner             = "AWS"
    source_identifier = "ROOT_ACCOUNT_MFA_ENABLED"
  }

  depends_on = [aws_config_configuration_recorder_status.main]
}

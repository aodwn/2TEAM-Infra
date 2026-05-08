locals {
  # 기존 생성 버킷 이름 그대로 사용 (Seoul ap-northeast-2)
  # 2team-hometax-db      → DB 백업용 (생성일: 2026-04-03)
  # 2team-hometax-storage → 정적 자산 / 스토리지용 (생성일: 2026-04-01)
  # logs 버킷은 신규 생성
  backup_bucket_name = "2team-hometax-db"
  logs_bucket_name   = "2team-hometax-logs"
  static_bucket_name = "2team-hometax-storage"
}

# 1. DB Backup Bucket
# 기존 버킷(2team-hometax-db)을 Terraform으로 관리하려면 import 필요:
#   terraform import module.s3.aws_s3_bucket.backup 2team-hometax-db
resource "aws_s3_bucket" "backup" {
  bucket        = local.backup_bucket_name
  force_destroy = false
}

resource "aws_s3_bucket_versioning" "backup_versioning" {
  bucket = aws_s3_bucket.backup.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "backup_lifecycle" {
  bucket = aws_s3_bucket.backup.id
  rule {
    id     = "glacier_transition"
    status = "Enabled"
    filter {}
    transition {
      days          = 90
      storage_class = "GLACIER"
    }
  }
}

# 2. Logs Bucket
resource "aws_s3_bucket" "logs" {
  bucket        = local.logs_bucket_name
  force_destroy = false
}

resource "aws_s3_bucket_versioning" "logs_versioning" {
  bucket = aws_s3_bucket.logs.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "logs_lifecycle" {
  bucket = aws_s3_bucket.logs.id
  rule {
    id     = "delete_after_365_days"
    status = "Enabled"
    filter {}
    expiration {
      days = 365
    }
  }
}

# 3. Static / Storage Bucket
# 기존 버킷(2team-hometax-storage)을 Terraform으로 관리하려면 import 필요:
#   terraform import module.s3.aws_s3_bucket.static 2team-hometax-storage
resource "aws_s3_bucket" "static" {
  bucket        = local.static_bucket_name
  force_destroy = false
}

resource "aws_s3_bucket_versioning" "static_versioning" {
  bucket = aws_s3_bucket.static.id
  versioning_configuration {
    status = "Enabled"
  }
}

# ------------------------------------------------------------------------------
# Security Configurations (H-05)
# ------------------------------------------------------------------------------

resource "aws_s3_bucket_public_access_block" "backup" {
  bucket                  = aws_s3_bucket.backup.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "backup" {
  bucket = aws_s3_bucket.backup.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "logs" {
  bucket                  = aws_s3_bucket.logs.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "logs" {
  bucket = aws_s3_bucket.logs.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "static" {
  bucket                  = aws_s3_bucket.static.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "static" {
  bucket = aws_s3_bucket.static.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

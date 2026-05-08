# ==============================================================================
# automation EC2 IAM Role
#
# 목적:
#   - S3에서 kubespray-hosts.yaml 다운로드 (terraform apply 자동화)
#   - EKS kubeconfig 조회 (서울 클러스터 통제)
#   - SSM Session Manager 접속 (Bastion 없이 접근 가능)
#
# 연관 리소스:
#   - aws_instance.automation → iam_instance_profile 참조
# ==============================================================================

resource "aws_iam_role" "automation" {
  name = "${var.project}-automation-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
    }]
  })

  tags = {
    Name    = "${var.project}-automation-role"
    Project = var.project
  }
}

# S3 — Terraform state 읽기/쓰기 (cloud/onpre 레이어 공통)
resource "aws_iam_role_policy" "automation_s3" {
  name = "${var.project}-automation-s3-policy"
  role = aws_iam_role.automation.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "s3:GetObject",
        "s3:PutObject",
        "s3:DeleteObject",
        "s3:ListBucket"
      ]
      Resource = [
        "arn:aws:s3:::2team-terraform-state",
        "arn:aws:s3:::2team-terraform-state/*"
      ]
    }]
  })
}

# DynamoDB — Terraform state lock (2team-terraform-lock, ap-northeast-1)
resource "aws_iam_role_policy" "automation_dynamodb" {
  name = "${var.project}-automation-dynamodb-policy"
  role = aws_iam_role.automation.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "dynamodb:GetItem",
        "dynamodb:PutItem",
        "dynamodb:DeleteItem",
        "dynamodb:DescribeTable"
      ]
      Resource = "arn:aws:dynamodb:ap-northeast-1:*:table/2team-terraform-lock"
    }]
  })
}

# EKS — 서울 클러스터 kubeconfig 조회 및 통제
resource "aws_iam_role_policy" "automation_eks" {
  name = "${var.project}-automation-eks-policy"
  role = aws_iam_role.automation.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "eks:DescribeCluster",
        "eks:ListClusters",
        "eks:AccessKubernetesApi",
        "eks:DescribeAddon",
        "eks:ListAddons"
      ]
      Resource = "*"
    }]
  })
}

# ECR — 서울 ECR 이미지 push/pull (CI/CD 파이프라인)
resource "aws_iam_role_policy" "automation_ecr" {
  name = "${var.project}-automation-ecr-policy"
  role = aws_iam_role.automation.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "ecr:GetAuthorizationToken",
        "ecr:BatchCheckLayerAvailability",
        "ecr:GetDownloadUrlForLayer",
        "ecr:BatchGetImage",
        "ecr:PutImage",
        "ecr:InitiateLayerUpload",
        "ecr:UploadLayerPart",
        "ecr:CompleteLayerUpload"
      ]
      Resource = "*"
    }]
  })
}

# Route53 — Burst 시 가중치 자동 조정 (시나리오 1)
resource "aws_iam_role_policy" "automation_route53" {
  name = "${var.project}-automation-route53-policy"
  role = aws_iam_role.automation.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "route53:ChangeResourceRecordSets",
          "route53:ListResourceRecordSets",
          "route53:GetHostedZone"
        ]
        Resource = "arn:aws:route53:::hostedzone/*"
      },
      {
        Effect   = "Allow"
        Action   = ["route53:ListHostedZones"]
        Resource = "*"
      }
    ]
  })
}

# DMS — CDC lag 확인 및 태스크 제어 (Burst/Failback 자동화)
resource "aws_iam_role_policy" "automation_dms" {
  name = "${var.project}-automation-dms-policy"
  role = aws_iam_role.automation.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "dms:DescribeReplicationTasks",
        "dms:StartReplicationTask",
        "dms:StopReplicationTask",
        "dms:DescribeReplicationInstances"
      ]
      Resource = "*"
    }]
  })
}

# SSM — Session Manager 접속 (Bastion 없이 관리 가능)
resource "aws_iam_role_policy_attachment" "automation_ssm" {
  role       = aws_iam_role.automation.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

# Instance Profile — EC2에 Role 부착용
resource "aws_iam_instance_profile" "automation" {
  name = "${var.project}-automation-profile"
  role = aws_iam_role.automation.name
}

# ==============================================================================
# DB EC2 IAM Role
#
# 목적:
#   - S3 WAL 아카이빙 및 pg_dump 백업 업로드
#   - SSM Session Manager 접속
#
# 연관 리소스:
#   - aws_instance.db → iam_instance_profile 참조
# ==============================================================================

resource "aws_iam_role" "db" {
  name = "${var.project}-db-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
    }]
  })

  tags = {
    Name    = "${var.project}-db-role"
    Project = var.project
  }
}

# S3 — WAL 아카이빙 및 pg_dump 백업 업로드
resource "aws_iam_role_policy" "db_s3" {
  name = "${var.project}-db-s3-policy"
  role = aws_iam_role.db.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "s3:PutObject",
        "s3:GetObject",
        "s3:ListBucket",
        "s3:DeleteObject"
      ]
      Resource = [
        "arn:aws:s3:::2team-terraform-state",
        "arn:aws:s3:::2team-terraform-state/onpre/backup/*"
      ]
    }]
  })
}

# S3 — 양방향 DMS CDC WAL 아카이빙 (2team-hometax-db 버킷)
resource "aws_iam_role_policy" "db_s3_wal" {
  name = "${var.project}-db-s3-wal-policy"
  role = aws_iam_role.db.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "s3:PutObject",
        "s3:GetObject",
        "s3:ListBucket"
      ]
      Resource = [
        "arn:aws:s3:::2team-hometax-db",
        "arn:aws:s3:::2team-hometax-db/*"
      ]
    }]
  })
}

# SSM — Session Manager 접속
resource "aws_iam_role_policy_attachment" "db_ssm" {
  role       = aws_iam_role.db.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

# Instance Profile — EC2에 Role 부착용
resource "aws_iam_instance_profile" "db" {
  name = "${var.project}-db-profile"
  role = aws_iam_role.db.name
}

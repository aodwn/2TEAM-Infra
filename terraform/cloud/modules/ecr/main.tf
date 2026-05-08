# ──────────────────────────────────────────────────────────────
# Harbor → ECR Replication 전용 IAM User
#
# Harbor는 EC2 Instance Profile을 직접 사용할 수 없으므로
# Access Key 기반 인증을 위한 전용 IAM User를 생성합니다.
#
# 권한: ECR push 최소 권한 (GetAuthorizationToken은 * 필수, push는 레포 ARN 한정)
# 주의: access_key / secret_key는 sensitive 처리
#       output 또는 state에 평문으로 노출되지 않도록 주의
# ──────────────────────────────────────────────────────────────
resource "aws_iam_user" "harbor_replication" {
  name = "${var.project_name}-harbor-ecr-replication"

  tags = {
    Name    = "${var.project_name}-harbor-ecr-replication"
    Purpose = "Harbor to ECR image replication"
  }
}

resource "aws_iam_user_policy" "harbor_ecr_push" {
  name = "${var.project_name}-harbor-ecr-push-policy"
  user = aws_iam_user.harbor_replication.name

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        # GetAuthorizationToken은 리소스 한정 불가 — * 필수
        Effect   = "Allow"
        Action   = ["ecr:GetAuthorizationToken"]
        Resource = "*"
      },
      {
        # push에 필요한 최소 권한 — 레포 ARN으로 한정
        Effect = "Allow"
        Action = [
          "ecr:BatchCheckLayerAvailability",
          "ecr:DescribeRepositories",
          "ecr:GetDownloadUrlForLayer",
          "ecr:BatchGetImage",
          "ecr:PutImage",
          "ecr:InitiateLayerUpload",
          "ecr:UploadLayerPart",
          "ecr:CompleteLayerUpload"
        ]
        Resource = [
          aws_ecr_repository.frontend.arn,
          aws_ecr_repository.backend.arn
        ]
      }
    ]
  })
}

resource "aws_iam_access_key" "harbor_replication" {
  user = aws_iam_user.harbor_replication.name
}

resource "aws_ecr_repository" "frontend" {
  name                 = "nts-dr/frontend"
  image_tag_mutability = "MUTABLE"
  force_delete         = true

  image_scanning_configuration {
    scan_on_push = true
  }
}

resource "aws_ecr_repository" "backend" {
  name                 = "nts-dr/backend"
  image_tag_mutability = "MUTABLE"
  force_delete         = true

  image_scanning_configuration {
    scan_on_push = true
  }
}

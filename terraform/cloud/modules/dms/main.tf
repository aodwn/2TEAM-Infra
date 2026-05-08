# ==============================================================================
# AWS DMS — 온프레미스 PostgreSQL → RDS CDC 실시간 동기화
#
# 역할:
#   온프레미스 DB Primary를 소스, 서울 RDS(seoul-dr-replica)를 타겟으로
#   Full Load + CDC 방식 실시간 복제 수행
#
# 온프레미스 PostgreSQL 사전 요건 (Ansible 또는 수동 설정):
#   wal_level = logical
#   max_replication_slots = 5
#   max_wal_senders = 10
#
# 네트워크: 온프레미스 ↔ AWS 연결은 VPC Peering 경유
#
# 패스워드 자동화:
#   - 온프레미스 DB: SSM Parameter Store /hometax/onprem/db-password (1회 저장 후 자동 조회)
#   - RDS: manage_master_user_password=true → Secrets Manager ARN으로 DMS 직접 인증
# ==============================================================================

data "aws_region" "current" {}

# ------------------------------------------------------------------------------
# DMS VPC Role — DMS가 VPC 내 네트워크 인터페이스를 관리하는 데 필요
# 이름은 반드시 "dms-vpc-role" 이어야 함 (AWS 고정 이름)
# ------------------------------------------------------------------------------
resource "aws_iam_role" "dms_vpc" {
  name = "dms-vpc-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "dms.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "dms_vpc" {
  role       = aws_iam_role.dms_vpc.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonDMSVPCManagementRole"
}

# ------------------------------------------------------------------------------
# DMS Secrets Manager Role
# DMS 타겟 엔드포인트가 RDS Secrets Manager에서 패스워드를 직접 조회하는 데 필요
# ------------------------------------------------------------------------------
resource "aws_iam_role" "dms_secrets" {
  name = "hometax-dms-secrets-role"

  # Secrets Manager 연동 시 리전별 서비스 프린시플 필수
  # (글로벌 dms.amazonaws.com 사용 시 CreateEndpoint 400 오류 발생)
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "dms.${data.aws_region.current.name}.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "dms_secrets" {
  name = "hometax-dms-secrets-policy"
  role = aws_iam_role.dms_secrets.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"]
        Resource = var.rds_master_secret_arn
      }
    ]
  })
}

# ------------------------------------------------------------------------------
# SSM Parameter Store — 온프레미스 DB 패스워드 자동 조회
# 1회 저장: aws ssm put-parameter \
#   --name "/hometax/onprem/db-password" \
#   --value "<실제_패스워드>" \
#   --type SecureString
# ------------------------------------------------------------------------------
data "aws_ssm_parameter" "onprem_db_password" {
  name            = var.onprem_db_password_ssm_path
  with_decryption = true
}

# ------------------------------------------------------------------------------
# DMS Replication Subnet Group
# ------------------------------------------------------------------------------
resource "aws_dms_replication_subnet_group" "main" {
  replication_subnet_group_id          = "hometax-dms-subnet-group"
  replication_subnet_group_description = "DMS subnet group for hometax onprem to RDS replication"
  subnet_ids                           = var.subnets

  depends_on = [aws_iam_role_policy_attachment.dms_vpc]
}

# ------------------------------------------------------------------------------
# Security Group — DMS 복제 인스턴스용
# ------------------------------------------------------------------------------
resource "aws_security_group" "dms" {
  name        = "hometax-dms-sg"
  description = "DMS replication instance SG"
  vpc_id      = var.vpc_id

  # 온프레미스 PostgreSQL 접근 (VPC Peering 경유)
  egress {
    description = "On-premise PostgreSQL (via VPC Peering)"
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    cidr_blocks = compact([var.onprem_cidr, var.onprem_cidr_secondary])
  }

  # RDS PostgreSQL 접근
  egress {
    description     = "RDS PostgreSQL target"
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = [var.rds_security_group_id]
  }

  # Secrets Manager 접근 (DMS target endpoint 인증)
  egress {
    description = "Secrets Manager HTTPS"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "hometax-dms-sg"
  }
}

# RDS SG에 DMS → RDS 인그레스 허용
resource "aws_security_group_rule" "rds_from_dms" {
  type                     = "ingress"
  description              = "DMS replication instance to RDS"
  from_port                = 5432
  to_port                  = 5432
  protocol                 = "tcp"
  security_group_id        = var.rds_security_group_id
  source_security_group_id = aws_security_group.dms.id
}

# RDS SG(= Secrets Manager VPC 엔드포인트 SG)에 DMS → 443 인그레스 허용
resource "aws_security_group_rule" "rds_from_dms_secretsmanager" {
  type                     = "ingress"
  description              = "DMS to Secrets Manager VPC endpoint"
  from_port                = 443
  to_port                  = 443
  protocol                 = "tcp"
  security_group_id        = var.rds_security_group_id
  source_security_group_id = aws_security_group.dms.id
}

# ------------------------------------------------------------------------------
# DMS Replication Instance
# ------------------------------------------------------------------------------
resource "aws_dms_replication_instance" "main" {
  replication_instance_id    = "hometax-dms-rep-instance"
  replication_instance_class = "dms.t3.medium"
  allocated_storage          = 50

  vpc_security_group_ids      = [aws_security_group.dms.id]
  replication_subnet_group_id = aws_dms_replication_subnet_group.main.id

  multi_az            = false
  publicly_accessible = false

  auto_minor_version_upgrade = true
  apply_immediately          = true

  tags = {
    Name = "hometax-dms-rep-instance"
  }
}

# ------------------------------------------------------------------------------
# Source Endpoint — 온프레미스 PostgreSQL Primary
# 패스워드: SSM Parameter Store 자동 조회
# ------------------------------------------------------------------------------
resource "aws_dms_endpoint" "source" {
  endpoint_id   = "hometax-onprem-pg-source"
  endpoint_type = "source"
  engine_name   = "postgres"

  server_name   = var.onprem_db_host
  port          = 5432
  database_name = var.onprem_db_name
  username      = var.onprem_db_username
  password      = data.aws_ssm_parameter.onprem_db_password.value

  extra_connection_attributes = "pluginName=pglogical;heartbeatEnable=true;heartbeatFrequency=5"

  tags = {
    Name = "hometax-onprem-pg-source"
  }

  # 태스크 실행 중 엔드포인트 수정 불가 (InvalidResourceStateFault)
  # 변경 필요 시: 태스크 중지 → terraform apply → 태스크 재시작
  lifecycle {
    ignore_changes = [password, server_name, port, database_name, username, extra_connection_attributes, postgres_settings]
  }
}

# ------------------------------------------------------------------------------
# Target Endpoint — 서울 RDS PostgreSQL
# 패스워드: RDS Secrets Manager ARN 직접 연동 (패스워드 변수 불필요)
# ------------------------------------------------------------------------------
resource "aws_dms_endpoint" "target" {
  endpoint_id   = "hometax-rds-pg-target"
  endpoint_type = "target"
  engine_name   = "postgres"

  # secrets_manager 방식 사용 시 server_name/port는 Secrets Manager에서 자동 조회
  # → server_name, port 중복 지정 불가 (conflicts with secrets_manager_access_role_arn)
  database_name = var.rds_db_name

  secrets_manager_arn             = var.rds_master_secret_arn
  secrets_manager_access_role_arn = aws_iam_role.dms_secrets.arn

  tags = {
    Name = "hometax-rds-pg-target"
  }

  # 태스크 실행 중 엔드포인트 수정 불가 (InvalidResourceStateFault)
  lifecycle {
    ignore_changes = [secrets_manager_arn, secrets_manager_access_role_arn, database_name]
  }
}

# ------------------------------------------------------------------------------
# Replication Task — Full Load + CDC
# ------------------------------------------------------------------------------
resource "aws_dms_replication_task" "main" {
  replication_task_id      = "hometax-onprem-to-rds-cdc"
  replication_instance_arn = aws_dms_replication_instance.main.replication_instance_arn
  source_endpoint_arn      = aws_dms_endpoint.source.endpoint_arn
  target_endpoint_arn      = aws_dms_endpoint.target.endpoint_arn
  migration_type           = "full-load-and-cdc"

  table_mappings = jsonencode({
    rules = [{
      rule-type = "selection"
      rule-id   = "1"
      rule-name = "include-all-tables"
      object-locator = {
        schema-name = "%"
        table-name  = "%"
      }
      rule-action = "include"
    }]
  })

  replication_task_settings = jsonencode({
    TargetMetadata = {
      SupportLobs        = true
      FullLobMode        = false
      LimitedSizeLobMode = true
      LobMaxSize         = 32
    }
    FullLoadSettings = {
      TargetTablePrepMode = "DO_NOTHING"
      MaxFullLoadSubTasks = 8
      CommitRate          = 50000
    }
    Logging = {
      EnableLogging = true
      LogComponents = [
        { Id = "SOURCE_UNLOAD", Severity = "LOGGER_SEVERITY_DEFAULT" },
        { Id = "TARGET_LOAD",   Severity = "LOGGER_SEVERITY_DEFAULT" },
        { Id = "TASK_MANAGER",  Severity = "LOGGER_SEVERITY_DEFAULT" }
      ]
    }
  })

  tags = {
    Name = "hometax-onprem-to-rds-cdc"
  }
}

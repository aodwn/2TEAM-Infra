resource "aws_db_subnet_group" "main" {
  name       = "hometax-rds-subnet-group"
  subnet_ids = var.subnets
}

data "aws_vpc" "selected" {
  id = var.vpc_id
}

resource "aws_security_group" "rds" {
  name        = "hometax-rds-sg"
  description = "Security group for RDS allowing on-premise and VPC access"
  vpc_id      = var.vpc_id

  ingress {
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    cidr_blocks = compact([var.onprem_cidr, var.onprem_cidr_secondary])
  }

  ingress {
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    cidr_blocks = [data.aws_vpc.selected.cidr_block]
  }

  # 양방향 DMS CDC — RDS→온프레 역방향 접속 경로 (Tokyo NAT GW)
  ingress {
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    cidr_blocks = ["${var.tokyo_nat_gw_ip}/32"]
    description = "Tokyo NAT GW - RDS to On-prem Reverse DMS CDC"
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_kms_key" "rds" {
  description             = "KMS key for RDS encryption"
  deletion_window_in_days = 7
  enable_key_rotation     = true
}

resource "aws_iam_role" "rds_monitoring" {
  name = "hometax-rds-monitoring-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "monitoring.rds.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "rds_monitoring" {
  role       = aws_iam_role.rds_monitoring.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonRDSEnhancedMonitoringRole"
}

resource "aws_db_parameter_group" "main" {
  name   = "hometax-pg14"
  family = "postgres14"

  # max_connections는 static 파라미터 → pending-reboot 필수
  parameter {
    name         = "max_connections"
    value        = "500"
    apply_method = "pending-reboot"
  }
  # log_min_duration_statement는 dynamic 파라미터 → immediate 가능
  parameter {
    name         = "log_min_duration_statement"
    value        = "1000"
    apply_method = "immediate"
  }

  # 양방향(Logical) 복제 필수 파라미터
  parameter {
    name         = "rds.logical_replication"
    value        = "1"
    apply_method = "pending-reboot"
  }
  parameter {
    name         = "shared_preload_libraries"
    value        = "pg_stat_statements,pglogical"
    apply_method = "pending-reboot"
  }
}

resource "aws_db_instance" "main" {
  identifier = "seoul-dr-replica"

  engine         = "postgres"
  engine_version = "14"
  instance_class = "db.t3.medium"

  db_name  = "hometax_db"
  username = "hometax"
  # C-06 fix: RDS 자체 Secrets Manager 연동으로 패스워드 평문 State 저장 방지
  # 패스워드는 AWS Secrets Manager에 자동 저장·로테이션됨
  manage_master_user_password = true

  allocated_storage = 500
  storage_type      = "gp3"
  storage_encrypted = true
  kms_key_id        = aws_kms_key.rds.arn

  multi_az               = true
  db_subnet_group_name   = aws_db_subnet_group.main.name
  vpc_security_group_ids = [aws_security_group.rds.id]
  parameter_group_name   = aws_db_parameter_group.main.name

  deletion_protection       = false
  skip_final_snapshot       = true

  backup_retention_period = 7

  monitoring_interval = 60
  monitoring_role_arn = aws_iam_role.rds_monitoring.arn

  performance_insights_enabled          = true
  performance_insights_retention_period = 7
}

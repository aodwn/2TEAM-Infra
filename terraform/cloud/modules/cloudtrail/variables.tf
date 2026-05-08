variable "project_name" {
  description = "Base project name"
  type        = string
}

variable "logs_bucket_name" {
  description = "S3 bucket name for CloudTrail and Config logs"
  type        = string
}

variable "backup_bucket_name" {
  description = "S3 backup bucket name for data event logging"
  type        = string
}

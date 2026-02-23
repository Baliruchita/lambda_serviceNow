
variable "region" {
  type        = string
  description = "AWS region"
  default     = "eu-north-1"
}

variable "aws_profile" {
  type        = string
  description = "AWS CLI profile"
  default     = "default"
}

variable "project" {
  type    = string
  default = "evtbridge-lambda-sqs"
}



variable "environment" {
  type    = string
  default = "dev"
}

variable "tags" {
  type        = map(string)
  default     = {}
  description = "Additional default tags"
}

variable "lambda_runtime" {
  type    = string
  default = "python3.12"
}

variable "lambda_timeout" {
  type    = number
  default = 30
}

variable "lambda_memory_mb" {
  type    = number
  default = 256
}

variable "cloudwatch_log_retention_days" {
  type    = number
  default = 14
}

variable "sqs_message_retention_seconds" {
  type    = number
  default = 345600 # 4 days
}

variable "sqs_visibility_timeout_seconds" {
  type    = number
  default = 60
}

/*variable "event_pattern" {
  description = "EventBridge event pattern"
  type        = any
  default     = {}
}*/
variable "event_pattern" {
  description = "EventBridge event pattern"
  type        = any
  # Provide a minimal, valid default — update to your needs
  default = {
    source = ["custom.myapp"]
    detail-type = ["lambda-trigger"]
  }
  validation {
    condition     = can(var.event_pattern.source) && length(var.event_pattern.source) > 0
    error_message = "event_pattern must include a non-empty 'source' array."
  }
}

# SQS mapping controls
variable "sqs_batch_size" {
  type    = number
  default = 5
}

variable "sqs_max_batching_window" {
  type    = number
  default = 1
}

# ServiceNow config

# ServiceNow config
variable "snow_instance" {
  type        = string
  description = "ServiceNow instance (e.g., dev12345)"
  default     = "dev192366"
  validation {
    condition     = length(var.snow_instance) > 0
    error_message = "snow_instance must be set (e.g., dev12345)."
  }
}

variable "snow_username" {
  type        = string
  sensitive   = true
  description = "ServiceNow username"
  default     = "admin"
  validation {
    condition     = length(var.snow_username) > 0
    error_message = "snow_username must be set."
  }
}

variable "snow_password" {
  type        = string
  sensitive   = true
  description = "ServiceNow password"
  default     = "Nn+RtE9Lx-g9"
  validation {
    condition     = length(var.snow_password) > 0
    error_message = "snow_password must be set."
  }
}


variable "snow_table" {
  type        = string
  default     = "incident"
  description = "ServiceNow table to create record in (default: incident)"
}
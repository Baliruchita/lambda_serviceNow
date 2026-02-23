locals {
  name_prefix = "${var.project}-${var.environment}"
}

# --- KMS for Lambda environment variable encryption ---
resource "aws_kms_key" "lambda_env" {
  description         = "KMS CMK for encrypting Lambda environment variables for ${local.name_prefix}"
  enable_key_rotation = true
}

resource "aws_kms_alias" "lambda_env_alias" {
  name          = "alias/${local.name_prefix}-lambda-env"
  target_key_id = aws_kms_key.lambda_env.key_id
}

# --- SQS (main + DLQ) with SSE enabled ---
resource "aws_sqs_queue" "dlq" {
  name                      = "${local.name_prefix}-dlq"
  message_retention_seconds = 1209600 # 14 days for DLQ
  sqs_managed_sse_enabled   = true
}

resource "aws_sqs_queue" "queue" {
  name                       = "${local.name_prefix}-queue"
  message_retention_seconds  = var.sqs_message_retention_seconds
  visibility_timeout_seconds = var.sqs_visibility_timeout_seconds
  sqs_managed_sse_enabled    = true

  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.dlq.arn
    maxReceiveCount     = 3
  })
}

# --- IAM Role for Lambda ---
data "aws_iam_policy_document" "lambda_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "lambda_exec" {
  name               = "${local.name_prefix}-lambda-exec"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
}

data "aws_iam_policy_document" "lambda_policy" {
  statement {
    sid = "AllowCloudWatchLogs"
    actions = [
      "logs:CreateLogGroup",
      "logs:CreateLogStream",
      "logs:PutLogEvents"
    ]
    resources = ["arn:aws:logs:*:*:*"]
  }

  # Allow sending to the queue (used by EventBridge path when ServiceNow fails)
  statement {
    sid     = "AllowSendMessageToQueue"
    actions = ["sqs:SendMessage"]
    resources = [aws_sqs_queue.queue.arn]
  }

  # Permissions needed when Lambda is triggered by SQS (service polls on your function's role)
  statement {
    sid = "AllowPollAndDeleteFromQueue"
    actions = [
      "sqs:ReceiveMessage",
      "sqs:DeleteMessage",
      "sqs:GetQueueAttributes",
      "sqs:GetQueueUrl"
    ]
    resources = [aws_sqs_queue.queue.arn]
  }

  statement {
    sid = "AllowKMSDecryptLambdaEnv"
    actions = [
      "kms:Decrypt",
      "kms:DescribeKey"
    ]
    resources = [aws_kms_key.lambda_env.arn]
  }
}

/*resource "aws_iam_policy" "lambda_inline" {
  name   = "${local.name_prefix}-lambda-policy"
  policy = data.aws_iam_policy_document.lambda_policy.json
}

resource "aws_iam_role_policy_attachment" "lambda_attach" {
  role       = aws_iam_role.lambda_exec.name
  policy_arn = aws_iam_policy.lambda_inline.arn
}*/
resource "aws_iam_role_policy" "lambda_inline" {
  name   = "${local.name_prefix}-lambda-inline"
  role   = aws_iam_role.lambda_exec.id
  policy = data.aws_iam_policy_document.lambda_policy.json
}

# --- Package Lambda code ---
data "archive_file" "lambda_zip" {
  type        = "zip"
  source_dir  = "${path.module}/lambda"
  output_path = "${path.module}/lambda/build/lambda.zip"
}

# --- CloudWatch Log Group for Lambda with retention ---
resource "aws_cloudwatch_log_group" "lambda" {
  name              = "/aws/lambda/${local.name_prefix}-fn"
  retention_in_days = var.cloudwatch_log_retention_days
}

# --- Lambda Function ---
resource "aws_lambda_function" "fn" {
  function_name = "${local.name_prefix}-fn"
  role          = aws_iam_role.lambda_exec.arn
  handler       = "handler.lambda_handler"
  runtime       = var.lambda_runtime
  timeout       = var.lambda_timeout
  memory_size   = var.lambda_memory_mb

  filename         = data.archive_file.lambda_zip.output_path
  source_code_hash = data.archive_file.lambda_zip.output_base64sha256

  # Encrypt environment vars with the KMS CMK
  kms_key_arn = aws_kms_key.lambda_env.arn

  environment {
    variables = {
      # SQS
      QUEUE_URL = aws_sqs_queue.queue.id

      # ServiceNow (set these via tfvars or environment)
      SNOW_INSTANCE = var.snow_instance            # e.g., dev12345
      SNOW_USERNAME = var.snow_username
      SNOW_PASSWORD = var.snow_password
      SNOW_TABLE    = var.snow_table               # e.g., incident
    }
  }

  depends_on = [
    aws_cloudwatch_log_group.lambda
  ]
}

# --- EventBridge Rule & Target (Event → Lambda) ---
resource "aws_cloudwatch_event_rule" "rule" {
  name          = "${local.name_prefix}-rule"
  event_pattern = jsonencode(var.event_pattern)
}

resource "aws_cloudwatch_event_target" "lambda_target" {
  rule      = aws_cloudwatch_event_rule.rule.name
  target_id = "invoke-${aws_lambda_function.fn.function_name}"
  arn       = aws_lambda_function.fn.arn
}

# Allow EventBridge to invoke Lambda
resource "aws_lambda_permission" "allow_eventbridge" {
  statement_id  = "AllowExecutionFromEventBridge"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.fn.function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.rule.arn
}

# --- Connect SQS → Lambda (event source mapping) ---
resource "aws_lambda_event_source_mapping" "sqs_trigger" {
  event_source_arn                   = aws_sqs_queue.queue.arn
  function_name                      = aws_lambda_function.fn.arn
  batch_size                         = var.sqs_batch_size
  maximum_batching_window_in_seconds = var.sqs_max_batching_window
  enabled                            = true
}
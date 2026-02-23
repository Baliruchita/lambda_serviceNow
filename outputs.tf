output "lambda_function_name" {
  value = aws_lambda_function.fn.function_name
}

output "sqs_queue_url" {
  value = aws_sqs_queue.queue.id
}

output "eventbridge_rule_arn" {
  value = aws_cloudwatch_event_rule.rule.arn
}

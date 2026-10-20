data "archive_file" "put_sent" {
  type        = "zip"
  source_dir  = "${path.module}/lambda"
  output_path = "${path.module}/put_sent.zip"
}

resource "aws_cloudwatch_log_group" "put_sent" {
  name              = "/aws/lambda/track-tracker-put-sent"
  retention_in_days = 14
}

resource "aws_iam_role" "put_sent" {
  name = "track-tracker-put-sent-lambda"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Principal = {
          Service = "lambda.amazonaws.com"
        }
        Action = "sts:AssumeRole"
      }
    ]
  })
}

resource "aws_iam_role_policy" "put_sent" {
  name = "track-tracker-put-sent"
  role = aws_iam_role.put_sent.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "WriteLogs"
        Effect = "Allow"
        Action = [
          "logs:CreateLogStream",
          "logs:PutLogEvents"
        ]
        Resource = "${aws_cloudwatch_log_group.put_sent.arn}:*"
      },
      {
        Sid    = "PutTrackSent"
        Effect = "Allow"
        Action = [
          "dynamodb:PutItem"
        ]
        Resource = aws_dynamodb_table.track_tracker.arn
      }
    ]
  })
}

resource "aws_lambda_function" "put_sent" {
  function_name    = "track-tracker-put-sent"
  filename         = data.archive_file.put_sent.output_path
  source_code_hash = data.archive_file.put_sent.output_base64sha256
  role             = aws_iam_role.put_sent.arn
  handler          = "handler.handler"
  runtime          = "python3.13"
  architectures    = ["arm64"]
  timeout          = 10
  memory_size      = 256

  environment {
    variables = {
      TABLE_NAME = aws_dynamodb_table.track_tracker.name
    }
  }

  depends_on = [
    aws_iam_role_policy.put_sent,
    aws_cloudwatch_log_group.put_sent
  ]
}

output "lambda_function_name" {
  description = "Name of the Lambda that writes track sends"
  value       = aws_lambda_function.put_sent.function_name
}

output "lambda_invoke_arn" {
  description = "Invoke ARN for API Gateway integration later"
  value       = aws_lambda_function.put_sent.invoke_arn
}

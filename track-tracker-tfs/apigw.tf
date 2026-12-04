resource "aws_apigatewayv2_api" "track_tracker" {
  name          = "track-tracker"
  protocol_type = "HTTP"
}

# Built-in JWT validation: signature (pool's public keys), expiry, issuer and audience. No code to run.
resource "aws_apigatewayv2_authorizer" "cognito" {
  api_id           = aws_apigatewayv2_api.track_tracker.id
  name             = "track-tracker-cognito"
  authorizer_type  = "JWT"
  identity_sources = ["$request.header.Authorization"]

  jwt_configuration {
    # Only tokens issued for our app client (aud claim in ID tokens, client_id claim in access tokens).
    audience = [aws_cognito_user_pool_client.api.id]
    # Must match the iss claim exactly: https://cognito-idp.<region>.amazonaws.com/<pool_id>
    issuer = "https://${aws_cognito_user_pool.track_tracker.endpoint}"
  }
}

resource "aws_apigatewayv2_integration" "put_sent" {
  api_id                 = aws_apigatewayv2_api.track_tracker.id
  integration_type       = "AWS_PROXY"
  integration_uri        = aws_lambda_function.put_sent.invoke_arn
  integration_method     = "POST"
  payload_format_version = "2.0"
}

resource "aws_apigatewayv2_route" "put_sent" {
  api_id    = aws_apigatewayv2_api.track_tracker.id
  route_key = "POST /sents"
  target    = "integrations/${aws_apigatewayv2_integration.put_sent.id}"

  authorization_type = "JWT"
  authorizer_id      = aws_apigatewayv2_authorizer.cognito.id
}

resource "aws_apigatewayv2_stage" "default" {
  api_id      = aws_apigatewayv2_api.track_tracker.id
  name        = "$default"
  auto_deploy = true
}

resource "aws_lambda_permission" "apigw_put_sent" {
  statement_id  = "AllowAPIGatewayInvokePutSent"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.put_sent.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.track_tracker.execution_arn}/*/POST/sents"
}

output "api_post_sents_url" {
  description = "POST URL to save a track send"
  value       = "${aws_apigatewayv2_api.track_tracker.api_endpoint}/sents"
}

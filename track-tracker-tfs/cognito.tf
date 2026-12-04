resource "aws_cognito_user_pool" "track_tracker" {
  name = "track-tracker"

  # Lite covers what we need (sign-in + JWTs for the API Gateway authorizer).
  user_pool_tier = "LITE"

  # Users sign in with their email. Fixed at creation: changing it replaces the pool.
  username_attributes      = ["email"]
  auto_verified_attributes = ["email"]

  # No self sign-up: only an admin can create users (they receive a temporary password by email).
  admin_create_user_config {
    allow_admin_create_user_only = true
  }

  password_policy {
    minimum_length                   = 12
    require_lowercase                = true
    require_uppercase                = true
    require_numbers                  = true
    require_symbols                  = true
    temporary_password_validity_days = 7
  }

  account_recovery_setting {
    recovery_mechanism {
      name     = "verified_email"
      priority = 1
    }
  }

  # Protected from destroy so the user pool (and its users) is kept. Set to INACTIVE first to really delete it.
  deletion_protection = "ACTIVE"

  tags = {
    Name    = "track-tracker"
    Project = "track-tracker"
  }
}

# Public client: requests come from the CLI/curl, where a secret could not be kept apart from the password.
# Changing generate_secret later replaces the client (new client ID).
resource "aws_cognito_user_pool_client" "api" {
  name         = "track-tracker-api"
  user_pool_id = aws_cognito_user_pool.track_tracker.id

  generate_secret = false

  # Sign in with email + password in one InitiateAuth call, and renew tokens without the password.
  explicit_auth_flows = [
    "ALLOW_USER_PASSWORD_AUTH",
    "ALLOW_REFRESH_TOKEN_AUTH",
  ]
}

output "cognito_user_pool_client_id" {
  description = "ID of the app client used to request tokens"
  value       = aws_cognito_user_pool_client.api.id
}

output "cognito_user_pool_id" {
  description = "ID of the Cognito user pool"
  value       = aws_cognito_user_pool.track_tracker.id
}

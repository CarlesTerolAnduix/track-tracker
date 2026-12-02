provider "aws" {
  region = "eu-south-2"
}

resource "aws_dynamodb_table" "track_tracker" {
  name         = "track-tracker"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "track_id"
  range_key    = "date#label"

  attribute {
    name = "track_id"
    type = "S"
  }

  attribute {
    name = "date#label"
    type = "S"
  }

  attribute {
    name = "label"
    type = "S"
  }

  attribute {
    name = "sent_date"
    type = "S"
  }

  # Signed, Pending, Declined. Lambda gives default value "Pending". See function validate() in lambda function.
  attribute {
    name = "status"
    type = "S"
  }

  # Query: all sends to one label, ordered by date.
  global_secondary_index {
    name            = "gsi_by_label"
    projection_type = "ALL"

    key_schema {
      attribute_name = "label"
      key_type       = "HASH"
    }

    # Makes multiple tracks per label unique.
    key_schema {
      attribute_name = "sent_date"
      key_type       = "RANGE"
    }
  }

  # Query: all sends in a date range, any label.
  global_secondary_index {
    name            = "gsi_by_status"
    projection_type = "ALL"

    # Partition key: always "SENT". Required because Query cannot start from a date range.
    key_schema {
      attribute_name = "status"
      key_type       = "HASH"
    }

    # Sort key: BETWEEN two timestamps returns every send in that period.
    key_schema {
      attribute_name = "sent_date"
      key_type       = "RANGE"
    }
  }

  point_in_time_recovery {
    enabled = true
  }

  server_side_encryption {
    enabled = true
  }

  tags = {
    Name    = "track-tracker"
    Project = "track-tracker"
  }
}

output "dynamodb_table_name" {
  description = "Name of the track tracker DynamoDB table"
  value       = aws_dynamodb_table.track_tracker.name
}
provider "aws" {
  region = "eu-south-2"
}

resource "aws_s3_bucket" "tracker_backend" {
  bucket = "tracker-backend-5236"
}

resource "aws_s3_bucket_versioning" "tracker_backend" {
  bucket = aws_s3_bucket.tracker_backend.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_public_access_block" "tracker_backend" {
  bucket = aws_s3_bucket.tracker_backend.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

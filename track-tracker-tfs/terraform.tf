terraform {
  required_version = ">= 1.10.0"

  backend "s3" {
    bucket       = "tracker-backend-5236"
    key          = "track-tracker/terraform.tfstate"
    region       = "eu-south-2"
    encrypt      = true
    use_lockfile = true
  }

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.0"
    }
  }
}

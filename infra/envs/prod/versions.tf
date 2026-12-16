terraform {
  required_version = ">= 1.6"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.70"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
  }

  # Remote state: values come from backend.hcl (output of infra/bootstrap).
  #   terraform init -backend-config=backend.hcl
  backend "s3" {}
}

provider "aws" {
  region = var.region
  default_tags {
    tags = {
      Project   = var.prefix
      Owner     = var.owner
      ManagedBy = "terraform"
    }
  }
}

# Same account, no default tags: the Learner Lab role may not tag DLM policies
# (dlm:TagResource is denied), so the snapshot policy is created untagged.
provider "aws" {
  alias  = "untagged"
  region = var.region
}

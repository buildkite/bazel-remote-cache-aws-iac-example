provider "aws" {
  region = local.region
}

data "aws_partition" "current" {}
data "aws_caller_identity" "current" {}
data "aws_availability_zones" "available" {}

data "aws_ssm_parameter" "fluentbit" {
  name = "/aws/service/aws-for-fluent-bit/stable"
}

locals {
  region     = "us-west-2"
  account_id = data.aws_caller_identity.current.account_id
  partition  = data.aws_partition.current.partition

  cluster_name = "bazel-remote"

  vpc_cidr = "10.0.0.0/16"
  azs      = slice(data.aws_availability_zones.available.names, 0, 3)

  container_name = "bazel_remote"
  container_port = 8080

  configured_volume_name      = "bazel-remote-cache-ebs-volume"
  bazel_remote_max_size       = "5"
  provisioned_ebs_volume_size = 10

  enable_alb_deletion_protection = false

  tags = {
    Name = local.cluster_name
  }
}

module "ecs_cluster" {
  source = "terraform-aws-modules/ecs/aws//modules/cluster"

  cluster_name = local.cluster_name

  # Capacity provider
  fargate_capacity_providers = {
    FARGATE = {
      default_capacity_provider_strategy = {
        weight = 100
      }
    }
  }

  tags = local.tags
}

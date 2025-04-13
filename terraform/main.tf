provider "aws" {
  region = local.region
}

data "aws_partition" "current" {}
data "aws_caller_identity" "current" {}
data "aws_availability_zones" "available" {}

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

################################################################################
# Cluster
################################################################################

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

################################################################################
# Task definition
################################################################################

data "aws_iam_policy_document" "task_exec_assume" {
  statement {
    sid     = "ECSTaskExecutionAssumeRole"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "task_exec" {
  name_prefix = "task_exec"
  description = "Task execution role for ${local.cluster_name}"

  assume_role_policy    = data.aws_iam_policy_document.task_exec_assume.json
  force_detach_policies = true

  tags = local.tags
}

resource "aws_iam_role_policy_attachment" "task_exec" {
  role       = aws_iam_role.task_exec.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

data "aws_iam_policy_document" "tasks_assume_role" {
  statement {
    sid     = "ECSTasksAssumeRole"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }

    # https://docs.aws.amazon.com/AmazonECS/latest/developerguide/task-iam-roles.html#create_task_iam_policy_and_role
    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = ["arn:${local.partition}:ecs:${local.region}:${local.account_id}:*"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_iam_role" "tasks" {
  name_prefix = "task-role"
  description = "Task role for ${local.cluster_name}"

  assume_role_policy    = data.aws_iam_policy_document.tasks_assume_role.json
  force_detach_policies = true

  tags = local.tags
}

resource "aws_ecs_task_definition" "bazel_remote_task_def" {
  family = "bazel_remote"
  cpu    = 1024
  memory = 2048

  container_definitions = jsonencode([
    {
      name      = "fluent_bit"
      image     = nonsensitive(data.aws_ssm_parameter.fluentbit.value)
      cpu       = 512
      memory    = 1024
      essential = true
    },
    {
      name      = local.container_name
      image     = "buchgr/bazel-remote-cache:v2.5.0"
      command   = ["--max_size", local.bazel_remote_max_size]
      cpu       = 512
      memory    = 1024
      essential = true
      user      = "1000:1000"
      mountPoints = [{
        // `/data` is the default dir path bazel-remote
        // uses for writing the cache entries.
        // To change it, add the `--dir` flag
        // in the `command` property above,
        // as well as modifying the path
        // here.
        containerPath = "/data"
        readOnly      = false
        sourceVolume  = local.configured_volume_name
      }]
      portMappings = [
        {
          containerPort = local.container_port
          hostPort      = local.container_port
        }
      ]
      dependsOn = [{
        containerName = "fluent_bit"
        condition     = "START"
      }]
    }
  ])

  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"

  task_role_arn      = aws_iam_role.tasks.arn
  execution_role_arn = aws_iam_role.task_exec.arn

  volume {
    name                = local.configured_volume_name
    configure_at_launch = true
  }

  tags = local.tags
}

################################################################################
# Service
################################################################################

resource "aws_security_group" "ecs_security_group" {
  name_prefix = "ecs_sg"
  description = "Security group for ECS services"
  vpc_id      = module.vpc.vpc_id

  lifecycle {
    create_before_destroy = true
  }

  tags = local.tags
}

resource "aws_vpc_security_group_ingress_rule" "alb_ingress" {
  description       = "Allow ALB ingress to ECS service."
  security_group_id = aws_security_group.ecs_security_group.id

  referenced_security_group_id = module.alb.security_group_id
  from_port                    = local.container_port
  to_port                      = local.container_port
  ip_protocol                  = "tcp"
}

resource "aws_vpc_security_group_egress_rule" "egress_all" {
  security_group_id = aws_security_group.ecs_security_group.id

  cidr_ipv4   = "0.0.0.0/0"
  ip_protocol = "-1"
}

resource "aws_iam_role" "managed_ebs_role" {
  name_prefix = "managed_ebs_role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Sid    = "AllowAccessToECSForInfrastructureManagement"
        Principal = {
          Service = "ecs.amazonaws.com"
        }
      },
    ]
  })

  force_detach_policies = true
  tags                  = local.tags
}

resource "aws_iam_role_policy_attachment" "managed_ebs_role_policy_attach" {
  role       = aws_iam_role.managed_ebs_role.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSInfrastructureRolePolicyForVolumes"
}

resource "aws_ecs_service" "bazel_remote" {
  name            = local.cluster_name
  cluster         = module.ecs_cluster.id
  task_definition = aws_ecs_task_definition.bazel_remote_task_def.arn
  desired_count   = 1
  depends_on      = [aws_vpc_security_group_ingress_rule.alb_ingress, aws_vpc_security_group_egress_rule.egress_all, aws_iam_role.managed_ebs_role, aws_iam_role_policy_attachment.managed_ebs_role_policy_attach]

  enable_execute_command = true

  load_balancer {
    target_group_arn = module.alb.target_groups["ecs"].arn
    container_name   = local.container_name
    container_port   = local.container_port
  }

  network_configuration {
    subnets         = module.vpc.private_subnets
    security_groups = [aws_security_group.ecs_security_group.id]
  }

  volume_configuration {
    name = local.configured_volume_name
    managed_ebs_volume {
      role_arn   = aws_iam_role.managed_ebs_role.arn
      encrypted  = true
      size_in_gb = local.provisioned_ebs_volume_size
      tag_specifications {
        resource_type  = "volume"
        propagate_tags = "SERVICE"
      }
    }
  }
}


################################################################################
# Supporting Resources
################################################################################

data "aws_ssm_parameter" "fluentbit" {
  name = "/aws/service/aws-for-fluent-bit/stable"
}

module "alb" {
  source  = "terraform-aws-modules/alb/aws"
  version = "~> 9.0"

  name = local.cluster_name

  load_balancer_type = "application"

  vpc_id  = module.vpc.vpc_id
  subnets = module.vpc.public_subnets

  enable_deletion_protection = local.enable_alb_deletion_protection

  # Security Group
  security_group_ingress_rules = {
    all_http = {
      from_port   = 80
      to_port     = 80
      ip_protocol = "tcp"
      cidr_ipv4   = "0.0.0.0/0"
    }
  }
  security_group_egress_rules = {
    all = {
      ip_protocol = "-1"
      cidr_ipv4   = module.vpc.vpc_cidr_block
    }
  }

  listeners = {
    ex_http = {
      port     = 80
      protocol = "HTTP"

      forward = {
        // The name of this key needs to match the key
        // of the target group definition to use from
        // below.
        target_group_key = "ecs"
      }
    }
  }

  target_groups = {
    ecs = {
      backend_protocol                  = "HTTP"
      backend_port                      = local.container_port
      target_type                       = "ip"
      deregistration_delay              = 5
      load_balancing_cross_zone_enabled = true

      health_check = {
        enabled             = true
        healthy_threshold   = 5
        interval            = 30
        matcher             = "200"
        path                = "/"
        port                = "traffic-port"
        protocol            = "HTTP"
        timeout             = 5
        unhealthy_threshold = 2
      }

      # There's nothing to attach here in this definition. Instead,
      # ECS will attach the IPs of the tasks to this target group
      create_attachment = false
    }
  }

  tags = local.tags
}

module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "5.19.0"

  name = local.cluster_name
  cidr = local.vpc_cidr

  azs             = local.azs
  private_subnets = [for k, v in local.azs : cidrsubnet(local.vpc_cidr, 4, k)]
  public_subnets  = [for k, v in local.azs : cidrsubnet(local.vpc_cidr, 8, k + 48)]

  enable_nat_gateway = true
  single_nat_gateway = true

  tags = local.tags
}

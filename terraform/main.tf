provider "aws" {
  region = local.region
}

data "aws_availability_zones" "available" {}

locals {
  region = "us-west-2"
  name   = "bazel-remote"

  vpc_cidr = "10.0.0.0/16"
  azs      = slice(data.aws_availability_zones.available.names, 0, 3)

  container_name = "bazel-remote"
  container_port = 8080

  tags = {
    Name = local.name
  }
}

################################################################################
# Cluster
################################################################################

module "ecs_cluster" {
  source = "terraform-aws-modules/ecs/aws//modules/cluster"

  cluster_name = local.name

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
# Service
################################################################################

resource "aws_ecs_task_definition" "bazel-remote-task-def" {
  family = "bazel-remote"
  container_definitions = jsonencode([
    {
      name      = "fluent-bit"
      image     = nonsensitive(data.aws_ssm_parameter.fluentbit.value)
      cpu       = 512
      memory    = 1024
      essential = true
    },
    {
      name      = local.container_name
      image     = "buchgr/bazel-remote-cache:v2.5.0"
      cpu       = 512
      memory    = 1024
      essential = true
      portMappings = [
        {
          containerPort = local.container_port
          hostPort      = 80
        }
      ]
      dependsOn = [{
        containerName = "fluent-bit"
        condition     = "START"
      }]
    }
  ])

  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"

  volume {
    name                = "bazel-remote-cache-ebs-volume"
    configure_at_launch = true
  }

  placement_constraints {
    type       = "memberOf"
    expression = "attribute:ecs.availability-zone in [us-west-2a, us-west-2b]"
  }

  tags = local.tags
}

resource "aws_security_group" "ecs-security-group" {
  name_prefix = "ecs-sg"
  description = "Security group for ECS services"
  vpc_id      = module.vpc.vpc_id

  lifecycle {
    create_before_destroy = true
  }

  tags = local.tags
}

resource "aws_vpc_security_group_ingress_rule" "alb-ingress" {
  description       = "Allow ALB ingress to ECS service."
  security_group_id = aws_security_group.ecs-security-group.id

  referenced_security_group_id = module.alb.security_group_id
  from_port                    = local.container_port
  to_port                      = local.container_port
  ip_protocol                  = "tcp"
}

resource "aws_vpc_security_group_egress_rule" "egress-all" {
  security_group_id = aws_security_group.example.id

  cidr_ipv4   = "0.0.0.0/0"
  from_port   = 0
  to_port     = 0
  ip_protocol = "-1"
}

resource "aws_iam_role" "managed-ebs-role" {
  name_prefix = "managed-ebs-role"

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

resource "aws_iam_role_policy_attachment" "managed-ebs-role-policy-attach" {
  role       = aws_iam_role.managed-ebs-role.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSInfrastructureRolePolicyForVolumes"
}

resource "aws_ecs_service" "bazel-remote" {
  name            = "bazel-remote"
  cluster         = module.ecs_cluster.id
  task_definition = aws_ecs_task_definition.bazel-remote-task-def.arn
  desired_count   = 1
  depends_on      = [aws_vpc_security_group_ingress_rule.alb-ingress, aws_vpc_security_group_egress_rule.egress-all, aws_iam_role_policy_attachment.managed-ebs-role-policy-attach]

  enable_execute_command = true

  ordered_placement_strategy {
    type  = "binpack"
    field = "cpu"
  }

  load_balancer {
    target_group_arn = module.alb.target_groups["ecs"].arn
    container_name   = local.container_name
    container_port   = local.container_port
  }

  placement_constraints {
    type       = "memberOf"
    expression = "attribute:ecs.availability-zone in [us-west-2a, us-west-2b]"
  }

  network_configuration {
    subnets         = module.vpc.private_subnets
    security_groups = [aws_security_group.ecs-security-group.id]
  }

  volume_configuration {
    name = "bazel-remote-cache-ebs-volume"
    managed_ebs_volume {
      role_arn   = aws_iam_role.managed-ebs-role.arn
      encrypted  = true
      size_in_gb = 10
      tag_specifications {
        resource_type  = "volume"
        propagate_tags = true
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

  name = local.name

  load_balancer_type = "application"

  vpc_id  = module.vpc.vpc_id
  subnets = module.vpc.public_subnets

  # For example only
  enable_deletion_protection = false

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

  name = local.name
  cidr = local.vpc_cidr

  azs             = local.azs
  private_subnets = [for k, v in local.azs : cidrsubnet(local.vpc_cidr, 4, k)]
  public_subnets  = [for k, v in local.azs : cidrsubnet(local.vpc_cidr, 8, k + 48)]

  enable_nat_gateway = true
  single_nat_gateway = true

  tags = local.tags
}

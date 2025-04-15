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

data "aws_iam_policy_document" "task_exec_logs" {
  statement {
    sid = "Logs"
    actions = [
      "logs:CreateLogGroup",
    ]
    resources = ["*"]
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

resource "aws_iam_policy" "task_exec_logs_policy" {
  name_prefix = "task_exec_logs_policy"
  description = "IAM policy for ECS container agent to allow CloudWatch access"
  policy      = data.aws_iam_policy_document.task_exec_logs.json
  tags        = local.tags
}

resource "aws_iam_role_policy_attachment" "cloudwatch_task_exec" {
  role       = aws_iam_role.task_exec.name
  policy_arn = aws_iam_policy.task_exec_logs_policy.arn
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

data "aws_iam_policy_document" "task_logs" {
  statement {
    sid = "Logs"
    actions = [
      "logs:CreateLogStream",
      "logs:CreateLogGroup",
      "logs:PutLogEvents"
    ]
    resources = ["*"]
  }
}

resource "aws_iam_policy" "task_logs_policy" {
  name_prefix = "task_logs_policy"
  description = "IAM policy to grant FluentBit container CloudWatch access"
  policy      = data.aws_iam_policy_document.task_logs.json
  tags        = local.tags
}

resource "aws_iam_role" "tasks" {
  name_prefix = "task-role"
  description = "Task role for ${local.cluster_name}"

  assume_role_policy    = data.aws_iam_policy_document.tasks_assume_role.json
  force_detach_policies = true

  tags = local.tags
}

resource "aws_iam_role_policy_attachment" "cloudwatch_task_attach" {
  role       = aws_iam_role.tasks.name
  policy_arn = aws_iam_policy.task_logs_policy.arn
}

resource "aws_ecs_task_definition" "bazel_remote_task_def" {
  family = "bazel_remote"
  cpu    = 1024
  memory = 2048

  container_definitions = jsonencode([
    {
      name              = "fluent_bit"
      image             = nonsensitive(data.aws_ssm_parameter.fluentbit.value)
      cpu               = 512
      memoryReservation = 50
      essential         = true
      user              = "0"
      logConfiguration = {
        logDriver = "awslogs"
        options = {
          "awslogs-group"         = "/ecs/ecs-aws-firelens-sidecar-container"
          "mode"                  = "non-blocking"
          "awslogs-create-group"  = "true"
          "max-buffer-size"       = "25m"
          "awslogs-region"        = local.region
          "awslogs-stream-prefix" = "firelens"
        }
      }
      firelensConfiguration = {
        type = "fluentbit"
      }
    },
    {
      name              = local.container_name
      image             = "quay.io/bazel-remote/bazel-remote:v2.5.1"
      command           = ["--max_size", local.bazel_remote_max_size]
      cpu               = 512
      memoryReservation = 100
      essential         = true
      user              = "0"
      logConfiguration = {
        logDriver = "awsfirelens",
        options = {
          "Name"                = "cloudwatch_logs"
          "region"              = local.region
          "log_key"             = "log",
          "log_group_name"      = "/ecs/containerinsights/clusters/${local.cluster_name}/containers/${local.container_name}",
          "auto_create_group"   = "true",
          "log_stream_name"     = local.container_name,
          "log_stream_template" = "$TaskID",
        }
      }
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
        },
        {
          containerPort = 9092
          hostPort      = 9092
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

  capacity_provider_strategy {
    base              = 0
    capacity_provider = "FARGATE"
    weight            = 100
  }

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

  wait_for_steady_state = true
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
        enabled           = true
        healthy_threshold = 5
        interval          = 30
        matcher           = "200"
        // A special endpoint path that points to an empty blog
        // that will always return a 200 OK.
        // https://github.com/buchgr/bazel-remote?tab=readme-ov-file#useful-endpoints
        path                = "/cas/e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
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

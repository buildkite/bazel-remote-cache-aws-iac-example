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

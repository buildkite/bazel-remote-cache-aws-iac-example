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

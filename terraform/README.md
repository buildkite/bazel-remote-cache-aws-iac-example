# ECS Clusters w/ Fargate

Configuration in this directory creates:

- ECS cluster using Fargate (on-demand and spot) capacity providers
- Example ECS service that utilizes
  - AWS Firelens using FluentBit sidecar container definition
  - Service connect configuration
  - Load balancer target group attachment
  - Security group for access to the example service

## Usage

To run this example you need to execute:

```bash
$ terraform init
$ terraform plan
$ terraform apply
```

Note that this example may create resources which will incur monetary charges on your AWS bill. Run `terraform destroy` when you no longer need these resources.

<!-- BEGIN_TF_DOCS -->

## Requirements

| Name                                                                     | Version   |
| ------------------------------------------------------------------------ | --------- |
| <a name="requirement_terraform"></a> [terraform](#requirement_terraform) | >= 1.0    |
| <a name="requirement_aws"></a> [aws](#requirement_aws)                   | >= 4.66.1 |

## Providers

| Name                                             | Version   |
| ------------------------------------------------ | --------- |
| <a name="provider_aws"></a> [aws](#provider_aws) | >= 4.66.1 |

## Modules

| Name                                                                                         | Source                        | Version |
| -------------------------------------------------------------------------------------------- | ----------------------------- | ------- |
| <a name="module_alb"></a> [alb](#module_alb)                                                 | terraform-aws-modules/alb/aws | ~> 9.0  |
| <a name="module_ecs_cluster"></a> [ecs_cluster](#module_ecs_cluster)                         | ../../modules/cluster         | n/a     |
| <a name="module_ecs_service"></a> [ecs_service](#module_ecs_service)                         | ../../modules/service         | n/a     |
| <a name="module_ecs_task_definition"></a> [ecs_task_definition](#module_ecs_task_definition) | ../../modules/service         | n/a     |
| <a name="module_vpc"></a> [vpc](#module_vpc)                                                 | terraform-aws-modules/vpc/aws | ~> 5.0  |

## Resources

| Name                                                                                                                                                      | Type        |
| --------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------- |
| [aws_service_discovery_http_namespace.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/service_discovery_http_namespace) | resource    |
| [aws_availability_zones.available](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/availability_zones)                     | data source |
| [aws_ssm_parameter.fluentbit](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/ssm_parameter)                               | data source |

## Inputs

No inputs.

## Outputs

| Name                                                                                                                                                     | Description                                                                          |
| -------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------ |
| <a name="output_cluster_arn"></a> [cluster_arn](#output_cluster_arn)                                                                                     | ARN that identifies the cluster                                                      |
| <a name="output_cluster_autoscaling_capacity_providers"></a> [cluster_autoscaling_capacity_providers](#output_cluster_autoscaling_capacity_providers)    | Map of capacity providers created and their attributes                               |
| <a name="output_cluster_capacity_providers"></a> [cluster_capacity_providers](#output_cluster_capacity_providers)                                        | Map of cluster capacity providers attributes                                         |
| <a name="output_cluster_id"></a> [cluster_id](#output_cluster_id)                                                                                        | ID that identifies the cluster                                                       |
| <a name="output_cluster_name"></a> [cluster_name](#output_cluster_name)                                                                                  | Name that identifies the cluster                                                     |
| <a name="output_service_autoscaling_policies"></a> [service_autoscaling_policies](#output_service_autoscaling_policies)                                  | Map of autoscaling policies and their attributes                                     |
| <a name="output_service_autoscaling_scheduled_actions"></a> [service_autoscaling_scheduled_actions](#output_service_autoscaling_scheduled_actions)       | Map of autoscaling scheduled actions and their attributes                            |
| <a name="output_service_container_definitions"></a> [service_container_definitions](#output_service_container_definitions)                               | Container definitions                                                                |
| <a name="output_service_iam_role_arn"></a> [service_iam_role_arn](#output_service_iam_role_arn)                                                          | Service IAM role ARN                                                                 |
| <a name="output_service_iam_role_name"></a> [service_iam_role_name](#output_service_iam_role_name)                                                       | Service IAM role name                                                                |
| <a name="output_service_iam_role_unique_id"></a> [service_iam_role_unique_id](#output_service_iam_role_unique_id)                                        | Stable and unique string identifying the service IAM role                            |
| <a name="output_service_id"></a> [service_id](#output_service_id)                                                                                        | ARN that identifies the service                                                      |
| <a name="output_service_name"></a> [service_name](#output_service_name)                                                                                  | Name of the service                                                                  |
| <a name="output_service_security_group_arn"></a> [service_security_group_arn](#output_service_security_group_arn)                                        | Amazon Resource Name (ARN) of the security group                                     |
| <a name="output_service_security_group_id"></a> [service_security_group_id](#output_service_security_group_id)                                           | ID of the security group                                                             |
| <a name="output_service_task_definition_arn"></a> [service_task_definition_arn](#output_service_task_definition_arn)                                     | Full ARN of the Task Definition (including both `family` and `revision`)             |
| <a name="output_service_task_definition_family"></a> [service_task_definition_family](#output_service_task_definition_family)                            | The unique name of the task definition                                               |
| <a name="output_service_task_definition_family_revision"></a> [service_task_definition_family_revision](#output_service_task_definition_family_revision) | The family and revision (family:revision) of the task definition                     |
| <a name="output_service_task_definition_revision"></a> [service_task_definition_revision](#output_service_task_definition_revision)                      | Revision of the task in a particular family                                          |
| <a name="output_service_task_exec_iam_role_arn"></a> [service_task_exec_iam_role_arn](#output_service_task_exec_iam_role_arn)                            | Task execution IAM role ARN                                                          |
| <a name="output_service_task_exec_iam_role_name"></a> [service_task_exec_iam_role_name](#output_service_task_exec_iam_role_name)                         | Task execution IAM role name                                                         |
| <a name="output_service_task_exec_iam_role_unique_id"></a> [service_task_exec_iam_role_unique_id](#output_service_task_exec_iam_role_unique_id)          | Stable and unique string identifying the task execution IAM role                     |
| <a name="output_service_task_set_arn"></a> [service_task_set_arn](#output_service_task_set_arn)                                                          | The Amazon Resource Name (ARN) that identifies the task set                          |
| <a name="output_service_task_set_id"></a> [service_task_set_id](#output_service_task_set_id)                                                             | The ID of the task set                                                               |
| <a name="output_service_task_set_stability_status"></a> [service_task_set_stability_status](#output_service_task_set_stability_status)                   | The stability status. This indicates whether the task set has reached a steady state |
| <a name="output_service_task_set_status"></a> [service_task_set_status](#output_service_task_set_status)                                                 | The status of the task set                                                           |
| <a name="output_service_tasks_iam_role_arn"></a> [service_tasks_iam_role_arn](#output_service_tasks_iam_role_arn)                                        | Tasks IAM role ARN                                                                   |
| <a name="output_service_tasks_iam_role_name"></a> [service_tasks_iam_role_name](#output_service_tasks_iam_role_name)                                     | Tasks IAM role name                                                                  |
| <a name="output_service_tasks_iam_role_unique_id"></a> [service_tasks_iam_role_unique_id](#output_service_tasks_iam_role_unique_id)                      | Stable and unique string identifying the tasks IAM role                              |
| <a name="output_task_definition_run_task_command"></a> [task_definition_run_task_command](#output_task_definition_run_task_command)                      | awscli command to run the standalone task                                            |

<!-- END_TF_DOCS -->

## License

Apache-2.0 Licensed. See [LICENSE](https://github.com/terraform-aws-modules/terraform-aws-ecs/blob/master/LICENSE).

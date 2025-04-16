# bazel-remote-iac

Pulumi and Terraform examples for running [bazel-remote](https://github.com/buchgr/bazel-remote) on AWS using ECS Fargate.
It provisions a full [Amazon Elastic Container Service (ECS) "Fargate"](https://aws.amazon.com/ecs) cluster and
related infrastructure for running a bazel-remote remote cache service accessible over the internet on port 80.

Both the Terraform and Pulumi versions do the same thing:

- ECS cluster using Fargate capacity provider
- `bazel-remote` ECS service that utilizes:
  - AWS Firelens using FluentBit sidecar container definition
  - Load balancer target group attachment
  - Security group for access to `bazel-remote`
  - EBS volume managed by ECS

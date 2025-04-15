package main

import (
	"fmt"

	"github.com/pulumi/pulumi-aws/sdk/v6/go/aws"
	"github.com/pulumi/pulumi-aws/sdk/v6/go/aws/ec2"
	"github.com/pulumi/pulumi-aws/sdk/v6/go/aws/ecs"
	"github.com/pulumi/pulumi-aws/sdk/v6/go/aws/iam"
	elb "github.com/pulumi/pulumi-aws/sdk/v6/go/aws/lb"
	"github.com/pulumi/pulumi-aws/sdk/v6/go/aws/ssm"
	awsVpc "github.com/pulumi/pulumi-aws/sdk/v6/go/aws/vpc"
	awsx "github.com/pulumi/pulumi-awsx/sdk/v2/go/awsx/ec2"
	"github.com/pulumi/pulumi/sdk/v3/go/pulumi"
)

const (
	provisionedEbsVolumeSizeGb = 10
	bazelRemoteMaxDiskSizeGb   = "5"
	volumeName                 = "ebs-volume"
	containerPort              = 8080
)

func createRoleWithAssumeRolePolicy(ctx *pulumi.Context, resourceName, sid, service string, tags pulumi.StringMap) (*iam.Role, error) {
	role, err := iam.NewRole(ctx, resourceName, &iam.RoleArgs{
		ForceDetachPolicies: pulumi.BoolPtr(true),
		AssumeRolePolicy: iam.GetPolicyDocumentOutput(ctx, iam.GetPolicyDocumentOutputArgs{
			Version: pulumi.StringPtr("2012-10-17"),
			Statements: iam.GetPolicyDocumentStatementArray{
				iam.GetPolicyDocumentStatementArgs{
					Sid:     pulumi.StringPtr(sid),
					Actions: pulumi.StringArray{pulumi.String("sts:AssumeRole")},
					Effect:  pulumi.StringPtr("Allow"),
					Principals: iam.GetPolicyDocumentStatementPrincipalArray{
						iam.GetPolicyDocumentStatementPrincipalArgs{
							Type:        pulumi.String("Service"),
							Identifiers: pulumi.StringArray{pulumi.String(service)},
						},
					},
				},
			},
		}).Json(),
		Tags: tags,
	})
	if err != nil {
		return nil, err
	}

	return role, nil
}

func createAndAttachPolicy(ctx *pulumi.Context, defaultTags pulumi.StringMap, roleName pulumi.StringOutput, sid, resourceName string, actions pulumi.StringArray) (*iam.Policy, error) {
	// Create an IAM policy to let fluent-bit write to
	// CloudWatch.
	policyDoc := iam.GetPolicyDocumentOutput(ctx, iam.GetPolicyDocumentOutputArgs{
		Version: pulumi.StringPtr("2012-10-17"),
		Statements: iam.GetPolicyDocumentStatementArray{
			iam.GetPolicyDocumentStatementArgs{
				Sid:       pulumi.StringPtr(sid),
				Effect:    pulumi.StringPtr("Allow"),
				Actions:   actions,
				Resources: pulumi.StringArray{pulumi.String("*")},
			},
		},
	})

	policy, err := iam.NewPolicy(ctx, resourceName, &iam.PolicyArgs{
		NamePrefix:  pulumi.StringPtr(resourceName),
		Description: pulumi.StringPtr("IAM policy to grant FluentBit container CloudWatch access"),
		Policy:      policyDoc.Json(),
		Tags:        defaultTags,
	})
	if err != nil {
		return nil, err
	}

	_, err = iam.NewPolicyAttachment(ctx, fmt.Sprintf("%s-attach", resourceName), &iam.PolicyAttachmentArgs{
		PolicyArn: policy.Arn,
		Roles:     pulumi.Array{roleName},
	})

	return policy, err
}

func main() {
	pulumi.Run(func(ctx *pulumi.Context) error {
		defaultTags := pulumi.StringMap{
			"Org":     pulumi.String(ctx.Organization()),
			"Project": pulumi.String(ctx.Project()),
			"Stack":   pulumi.String(ctx.Stack()),
		}

		region := aws.GetRegionOutput(ctx, aws.GetRegionOutputArgs{})
		awsIdentity, err := aws.GetCallerIdentity(ctx, &aws.GetCallerIdentityArgs{})
		if err != nil {
			return err
		}

		// Create a new VPC and subnets using AWS Crosswalk
		vpcCidrBlock := "10.0.0.0/16"
		vpc, err := awsx.NewVpc(ctx, "vpc", &awsx.VpcArgs{
			EnableDnsHostnames: pulumi.Bool(true),
			CidrBlock:          &vpcCidrBlock,
		})
		if err != nil {
			return err
		}

		// Create a SecurityGroup that permits HTTP ingress and unrestricted egress.
		webSg, err := ec2.NewSecurityGroup(ctx, "web-sg", &ec2.SecurityGroupArgs{
			VpcId: vpc.VpcId,
			Egress: ec2.SecurityGroupEgressArray{
				ec2.SecurityGroupEgressArgs{
					Protocol:   pulumi.String("-1"),
					FromPort:   pulumi.Int(0),
					ToPort:     pulumi.Int(0),
					CidrBlocks: pulumi.StringArray{pulumi.String("0.0.0.0/0")},
				},
			},
			Ingress: ec2.SecurityGroupIngressArray{
				ec2.SecurityGroupIngressArgs{
					Protocol:   pulumi.String("tcp"),
					FromPort:   pulumi.Int(80),
					ToPort:     pulumi.Int(80),
					CidrBlocks: pulumi.StringArray{pulumi.String("0.0.0.0/0")},
				},
			},
		})
		if err != nil {
			return err
		}

		// Create an ECS cluster to run a container-based service.
		cluster, err := ecs.NewCluster(ctx, "app-cluster", &ecs.ClusterArgs{
			Tags: defaultTags,
			Settings: ecs.ClusterSettingArray{
				ecs.ClusterSettingArgs{
					Name:  pulumi.String("containerInsights"),
					Value: pulumi.String("enabled"),
				},
			},
		})
		if err != nil {
			return err
		}

		// Create a load balancer to listen for HTTP traffic on port 80.
		webLb, err := elb.NewLoadBalancer(ctx, "web-lb", &elb.LoadBalancerArgs{
			Subnets:        vpc.PublicSubnetIds,
			SecurityGroups: pulumi.StringArray{webSg.ID().ToStringOutput()},
			Tags:           defaultTags,
		})
		if err != nil {
			return err
		}
		webTg, err := elb.NewTargetGroup(ctx, "web-tg", &elb.TargetGroupArgs{
			Port:       pulumi.Int(containerPort),
			Protocol:   pulumi.String("HTTP"),
			TargetType: pulumi.String("ip"),
			VpcId:      vpc.VpcId,
			HealthCheck: elb.TargetGroupHealthCheckPtr(&elb.TargetGroupHealthCheckArgs{
				Enabled:            pulumi.BoolPtr(true),
				HealthyThreshold:   pulumi.IntPtr(5),
				UnhealthyThreshold: pulumi.IntPtr(2),
				Interval:           pulumi.IntPtr(30),
				Matcher:            pulumi.StringPtr("200"),
				// A special endpoint path that points to an empty blog
				// that will always return a 200 OK.
				// https://github.com/buchgr/bazel-remote?tab=readme-ov-file#useful-endpoints
				Path:     pulumi.StringPtr("/cas/e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"),
				Port:     pulumi.StringPtr("traffic-port"),
				Protocol: pulumi.StringPtr("HTTP"),
				Timeout:  pulumi.IntPtr(5),
			}).ToTargetGroupHealthCheckPtrOutput(),
			Tags: defaultTags,
		})
		if err != nil {
			return err
		}
		webListener, err := elb.NewListener(ctx, "web-listener", &elb.ListenerArgs{
			LoadBalancerArn: webLb.Arn,
			Port:            pulumi.Int(80),
			DefaultActions: elb.ListenerDefaultActionArray{
				elb.ListenerDefaultActionArgs{
					Type:           pulumi.String("forward"),
					TargetGroupArn: webTg.Arn,
				},
			},
			Tags: defaultTags,
		})
		if err != nil {
			return err
		}

		fluentBitSsmParameter, err := ssm.LookupParameter(ctx, &ssm.LookupParameterArgs{
			Name: "/aws/service/aws-for-fluent-bit/stable",
		})
		if err != nil {
			return err
		}

		// Create an IAM role that can be used by our service's task.
		taskExecRole, err := createRoleWithAssumeRolePolicy(ctx, "task-exec-role", "AllowAssumeRole", "ecs-tasks.amazonaws.com", defaultTags)
		if err != nil {
			return err
		}
		_, err = iam.NewRolePolicyAttachment(ctx, "task-exec-policy", &iam.RolePolicyAttachmentArgs{
			Role:      taskExecRole.Name,
			PolicyArn: pulumi.String("arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"),
		})
		if err != nil {
			return err
		}

		_, err = createAndAttachPolicy(ctx, defaultTags, taskExecRole.Name, "AllowLogs", "task-exec-logs-policy", pulumi.StringArray{pulumi.String("logs:CreateLogGroup")})
		if err != nil {
			return err
		}

		// Create an IAM role that can be used by our service's task.
		taskRole, err := iam.NewRole(ctx, "task-role", &iam.RoleArgs{
			ForceDetachPolicies: pulumi.BoolPtr(true),
			AssumeRolePolicy: iam.GetPolicyDocumentOutput(ctx, iam.GetPolicyDocumentOutputArgs{
				Version: pulumi.StringPtr("2012-10-17"),
				Statements: iam.GetPolicyDocumentStatementArray{
					iam.GetPolicyDocumentStatementArgs{
						Sid:     pulumi.StringPtr("AllowAssumeRole"),
						Actions: pulumi.StringArray{pulumi.String("sts:AssumeRole")},
						Effect:  pulumi.StringPtr("Allow"),
						Principals: iam.GetPolicyDocumentStatementPrincipalArray{
							iam.GetPolicyDocumentStatementPrincipalArgs{
								Type:        pulumi.String("Service"),
								Identifiers: pulumi.StringArray{pulumi.String("ecs-tasks.amazonaws.com")},
							},
						},
						Conditions: iam.GetPolicyDocumentStatementConditionArray{
							iam.GetPolicyDocumentStatementConditionArgs{
								Test:     pulumi.String("ArnLike"),
								Variable: pulumi.String("aws:SourceArn"),
								Values:   pulumi.StringArray{pulumi.Sprintf("arn:aws:ecs:%s:%s:*", region.Name(), awsIdentity.AccountId)},
							},
							iam.GetPolicyDocumentStatementConditionArgs{
								Test:     pulumi.String("StringEquals"),
								Variable: pulumi.String("aws:SourceAccount"),
								Values:   pulumi.StringArray{pulumi.String(awsIdentity.AccountId)},
							},
						},
					},
				},
			}).Json(),
		})
		if err != nil {
			return err
		}

		// Create an IAM policy to let fluent-bit write to
		// CloudWatch.
		taskLogsPolicy, err := createAndAttachPolicy(ctx, defaultTags, taskRole.Name, "AllowLogs", "task-logs-policy", pulumi.StringArray{pulumi.String("logs:CreateLogStream"), pulumi.String("logs:CreateLogGroup"), pulumi.String("logs:PutLogEvents")})
		if err != nil {
			return err
		}

		appTask, err := ecs.NewTaskDefinition(ctx, "app-task", &ecs.TaskDefinitionArgs{
			Family:                  pulumi.String("fargate-task-definition"),
			Cpu:                     pulumi.String("1024"),
			Memory:                  pulumi.String("2048"),
			NetworkMode:             pulumi.String("awsvpc"),
			RequiresCompatibilities: pulumi.StringArray{pulumi.String("FARGATE")},
			ExecutionRoleArn:        taskExecRole.Arn,
			TaskRoleArn:             taskRole.Arn,
			Volumes: ecs.TaskDefinitionVolumeArray{
				ecs.TaskDefinitionVolumeArgs{
					ConfigureAtLaunch: pulumi.BoolPtr(true),
					Name:              pulumi.String(volumeName),
				},
			},
			ContainerDefinitions: pulumi.Sprintf(`[{
				"name": "fluent_bit",
				"image": %[1]q,
				"memoryReservation": 50,
				"cpu": 512,
				"user": "0",
				"logConfiguration": {
					"logDriver": "awslogs",
					"options": {
						"awslogs-group": "/ecs/ecs-aws-firelens-sidecar-container",
						"mode": "non-blocking",
						"awslogs-create-group": "true",
						"max-buffer-size": "25m",
						"awslogs-region": %[2]q,
						"awslogs-stream-prefix": "firelens"
					}
				},
				"firelensConfiguration": {
					"type": "fluentbit"
				}
			},
			{
				"name": "bazel_remote",
				"image": "quay.io/bazel-remote/bazel-remote:v2.5.1",
				"command": ["--max_size", %[3]q],
				"memoryReservation": 100,
				"cpu": 512,
				"user": "0",
				"dependsOn": [{
					"containerName": "fluent_bit",
        			"condition": "START"
				}],
				"mountPoints": [{
					"containerPath": "/data",
					"readOnly": false,
					"sourceVolume": %[4]q
				}],
				"logConfiguration": {
					"logDriver": "awsfirelens",
					"options": {
						"Name": "cloudwatch_logs",
						"region": %[2]q,
						"log_key": "log",
						"log_group_name": "/ecs/containerinsights/clusters/bazel-remote/containers/bazel_remote",
						"auto_create_group": "true",
						"log_stream_name": "bazel-remote",
						"log_stream_template": "$ecs_task_id"
					}
				},
				"portMappings": [{
					"containerPort": %[5]d,
					"hostPort": %[5]d,
					"protocol": "tcp"
				}]
			}]`, fluentBitSsmParameter.Value, region.Name(), bazelRemoteMaxDiskSizeGb, volumeName, containerPort),
			Tags: defaultTags,
		}, pulumi.DependsOn([]pulumi.Resource{taskLogsPolicy}))
		if err != nil {
			return err
		}

		// ECS needs an IAM role to provision and manage an EBS volume.
		managedEbsRole, err := createRoleWithAssumeRolePolicy(ctx, "managed-ebs-role", "AllowAccessToECSForInfrastructureManagement", "ecs.amazonaws.com", defaultTags)
		if err != nil {
			return err
		}

		// And attach the AWS managed policy `AmazonECSInfrastructureRolePolicyForVolumes`
		// to the above role.
		_, err = iam.NewPolicyAttachment(ctx, "managed-ebs-volume-policy-attach", &iam.PolicyAttachmentArgs{
			PolicyArn: pulumi.String("arn:aws:iam::aws:policy/service-role/AmazonECSInfrastructureRolePolicyForVolumes"),
			Roles:     pulumi.Array{managedEbsRole.Name},
		})
		if err != nil {
			return err
		}

		// Create a SecurityGroup that permits HTTP ingress and unrestricted egress.
		ecsSg, err := ec2.NewSecurityGroup(ctx, "ecs-sg", &ec2.SecurityGroupArgs{
			VpcId:       vpc.VpcId,
			Description: pulumi.StringPtr("Security group for ECS services"),
			Tags:        defaultTags,
		})
		if err != nil {
			return err
		}

		_, err = awsVpc.NewSecurityGroupIngressRule(ctx, "ecs-allow-alb-ingress", &awsVpc.SecurityGroupIngressRuleArgs{
			SecurityGroupId:           ecsSg.ID(),
			FromPort:                  pulumi.Int(containerPort),
			IpProtocol:                pulumi.String("tcp"),
			ToPort:                    pulumi.Int(containerPort),
			ReferencedSecurityGroupId: webSg.ID(),
			Tags:                      defaultTags,
		})
		if err != nil {
			return err
		}

		_, err = awsVpc.NewSecurityGroupEgressRule(ctx, "ecs-allow-egress", &awsVpc.SecurityGroupEgressRuleArgs{
			SecurityGroupId: ecsSg.ID(),
			IpProtocol:      pulumi.String("-1"),
			CidrIpv4:        pulumi.StringPtr("0.0.0.0/0"),
			Tags:            defaultTags,
		})
		if err != nil {
			return err
		}

		_, err = ecs.NewService(ctx, "app-svc", &ecs.ServiceArgs{
			Cluster:              cluster.Arn,
			DesiredCount:         pulumi.Int(1),
			EnableExecuteCommand: pulumi.BoolPtr(true),
			TaskDefinition:       appTask.Arn,
			WaitForSteadyState:   pulumi.BoolPtr(true),
			CapacityProviderStrategies: ecs.ServiceCapacityProviderStrategyArray{
				ecs.ServiceCapacityProviderStrategyArgs{
					Base:             pulumi.IntPtr(0),
					CapacityProvider: pulumi.String("FARGATE"),
					Weight:           pulumi.IntPtr(100),
				},
			},
			NetworkConfiguration: &ecs.ServiceNetworkConfigurationArgs{
				AssignPublicIp: pulumi.Bool(true),
				Subnets:        vpc.PublicSubnetIds,
				SecurityGroups: pulumi.StringArray{ecsSg.ID().ToStringOutput()},
			},
			VolumeConfiguration: ecs.ServiceVolumeConfigurationArgs{
				Name: pulumi.String(volumeName),
				ManagedEbsVolume: ecs.ServiceVolumeConfigurationManagedEbsVolumeArgs{
					RoleArn:   managedEbsRole.Arn,
					Encrypted: pulumi.BoolPtr(true),
					SizeInGb:  pulumi.IntPtr(provisionedEbsVolumeSizeGb),
					TagSpecifications: ecs.ServiceVolumeConfigurationManagedEbsVolumeTagSpecificationArray{
						ecs.ServiceVolumeConfigurationManagedEbsVolumeTagSpecificationArgs{
							ResourceType:  pulumi.String("volume"),
							PropagateTags: pulumi.String("SERVICE"),
						},
					},
				},
			},
			LoadBalancers: ecs.ServiceLoadBalancerArray{
				ecs.ServiceLoadBalancerArgs{
					TargetGroupArn: webTg.Arn,
					ContainerName:  pulumi.String("bazel_remote"),
					ContainerPort:  pulumi.Int(containerPort),
				},
			},
			Tags: defaultTags,
		}, pulumi.DependsOn([]pulumi.Resource{webListener}))
		if err != nil {
			return err
		}

		// Export the resulting web address.
		ctx.Export("url", webLb.DnsName)
		return nil
	})
}

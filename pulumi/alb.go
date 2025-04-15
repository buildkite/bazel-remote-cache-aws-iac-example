package main

import (
	"github.com/pulumi/pulumi-aws/sdk/v6/go/aws/ec2"
	elb "github.com/pulumi/pulumi-aws/sdk/v6/go/aws/lb"
	awsxEc2 "github.com/pulumi/pulumi-awsx/sdk/v2/go/awsx/ec2"

	"github.com/pulumi/pulumi/sdk/v3/go/pulumi"
)

type loadBalancer struct {
	SecurityGroup *ec2.SecurityGroup
	Elb           *elb.LoadBalancer
	TargetGroup   *elb.TargetGroup
	Listener      *elb.Listener
}

func createAlbAndListener(ctx *pulumi.Context, vpc *awsxEc2.Vpc, tags pulumi.StringMap) (*loadBalancer, error) {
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
		return nil, err
	}

	// Create a load balancer to listen for HTTP traffic on port 80.
	webLb, err := elb.NewLoadBalancer(ctx, "web-lb", &elb.LoadBalancerArgs{
		Subnets:        vpc.PublicSubnetIds,
		SecurityGroups: pulumi.StringArray{webSg.ID().ToStringOutput()},
		Tags:           tags,
	})
	if err != nil {
		return nil, err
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
		Tags: tags,
	})
	if err != nil {
		return nil, err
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
		Tags: tags,
	})
	if err != nil {
		return nil, err
	}

	return &loadBalancer{
		SecurityGroup: webSg,
		TargetGroup:   webTg,
		Listener:      webListener,
		Elb:           webLb,
	}, nil
}

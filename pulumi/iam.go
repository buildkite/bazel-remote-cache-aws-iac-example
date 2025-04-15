package main

import (
	"fmt"

	"github.com/pulumi/pulumi-aws/sdk/v6/go/aws/iam"
	"github.com/pulumi/pulumi/sdk/v3/go/pulumi"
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

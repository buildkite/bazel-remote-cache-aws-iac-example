# bazel-remote on AWS ECS Fargate using Go IaC

It provisions a full [Amazon Elastic Container Service (ECS) "Fargate"](https://aws.amazon.com/ecs) cluster and
related infrastructure for running a bazel-remote remote cache service accessible over the internet on port 80.

## Prerequisites

- [Install Pulumi](https://www.pulumi.com/docs/get-started/install/)
- [Configure Pulumi to Use AWS](https://www.pulumi.com/docs/intro/cloud-providers/aws/setup/) (if your AWS CLI is configured, no further changes are required)
- [Install Go](https://golang.org/doc/install)

## Running the Example

Clone this repo and `cd` into it.

Next, to deploy the application and its infrastructure, follow these steps:

1. Create a new stack, which is an isolated deployment target for this example:

   ```bash
   pulumi stack init dev
   ```

2. Set your desired AWS region:

   ```bash
   pulumi config set aws:region us-east-1 # any valid AWS region will work
   ```

3. Deploy everything with a single `pulumi up` command. This will show you a preview of changes first, which
   includes all of the required AWS resources (clusters, services, and the like). Don't worry if it's more than
   you expected -- this is one of the benefits of Pulumi, it configures everything so that so you don't need to!

   ```bash
   pulumi up
   ```

   After being prompted and selecting "yes", your deployment will begin. It'll complete in a few minutes.
   Notice that the automatically assigned load-balancer URL is printed as a stack output.

4. At this point, your app is running -- let's curl it. The CLI makes it easy to grab the URL:

   ```bash
   # If you copy/paste this command in your terminal,
   # be sure to remove any backslash (\) characters
   # that might have been added when you paste it.
   curl http://$(pulumi stack output url)/status
   ```

5. Once you are done, you can destroy all of the resources, and the stack:

   ```bash
   pulumi destroy
   pulumi stack rm
   ```

# AWS Shared VPC Module

This Terraform module creates a VPC that you share with the accounts in your
AWS organization. The module creates these items:

- A public subnet and a private subnet in each Availability Zone (AZ)
- NAT gateways for the private subnets
- VPC endpoints
- A network ACL for the private subnets
- VPC flow logs and DNS query logs
- An AWS RAM resource share for the private subnets and, optionally, the
  public subnets

## Prerequisites

- **AWS Organizations**: The account must be a member of an organization. The
  endpoint policies and the RAM share use the organization to control access.
- **S3 buckets**: You need one bucket for VPC flow logs and one bucket for
  Route 53 DNS query logs. Create the buckets before you use the module. You
  can use one bucket for the two types of logs.
- **Terraform**: Version 1.10.0 or later.
- **AWS provider**: Version 6.0 or later.

## Usage

```hcl
module "vpc" {
  source = "path/to/module"

  name                 = "shared"
  logging_bucket_dns   = "my-org-dns-logs"
  logging_bucket_flows = "my-org-flow-logs"

  tags = {
    Environment = "production"
  }
}
```

## Key Behavior

### Subnet Layout

The module divides the VPC CIDR block into two halves. The lower half is for
the private subnets. The upper half is for the public subnets.

The module divides each half into eight equal subnets. Each AZ gets one
private subnet and one public subnet. As a result, the module supports a
maximum of eight AZs.

With the default CIDR block `10.128.0.0/16`, each subnet is a /20. A /20
subnet has 4,091 usable IP addresses, because AWS reserves five addresses in
each subnet.

The VPC CIDR block must have a prefix length from /16 to /24. AWS does not
accept a subnet that is smaller than /28.

The `azs` variable is a set. The module puts the AZs in alphabetical order,
and the position of an AZ in that order sets the CIDR blocks of its subnets.
The first AZ gets the first subnet of each half, the second AZ gets the second
subnet, and so on. The sequence in which you write the AZs has no effect.

If `azs` is empty, the module uses the standard AZs that are available in the
region. It does not use Local Zones or Wavelength Zones.

Obey these rules after you create the VPC:

- Always set `azs`. If the set is empty, the module uses the AZs that AWS
  returns, and that list can change.
- Add only an AZ that comes after all current AZs in alphabetical order. For
  example, you can add `us-east-1c` to `us-east-1a` and `us-east-1b`.
- Do not remove an AZ, and do not add an AZ that comes before a current AZ.
  If you do, Terraform replaces the subnets of the AZs that move. Terraform
  cannot delete a subnet that contains resources.

### Route Tables

The default route table of the VPC is a private route table. Its default
route goes to the NAT gateway in the first AZ. If a subnet has no route table
association, it uses this route table. Thus, a subnet that you add outside the
module is not public by accident.

Each private subnet has its own route table. The public subnets share one
public route table. Its default route goes to the internet gateway.

### NAT Gateways

By default, the module creates one NAT gateway in each AZ.

If you set `natgw_per_az = false`, the module creates one NAT gateway in
the first AZ. All private subnets use this gateway. This option costs less.
But if the first AZ fails, the private subnets in all AZs lose internet access.

### Default Security Group

The module removes all rules from the default security group of the VPC. It
also adds `DO-NOT-USE` to the `Name` tag of the group. As a result, a resource
that uses the default security group gets no network access.

### Network ACLs

The private subnets use a custom network ACL with these rules:

- **Inbound**: Allow all traffic from the VPC CIDR block. Allow TCP and UDP
  ports 1024-65535 from `0.0.0.0/0` for return traffic through the NAT
  gateways. Allow ICMP from `0.0.0.0/0` for path MTU discovery and ping
  replies.
- **Outbound**: Allow all traffic.

The public subnets use the default network ACL. This network ACL allows all
traffic.

### VPC Endpoints

The module always creates the S3 and DynamoDB gateway endpoints, because
gateway endpoints are free.

Interface endpoints are optional. To create them, add the service names to the
`endpoints` variable:

```hcl
endpoints = {
  "ecr.dkr"    = true
  "ssm"        = true
  "email-smtp" = true # uses the SMTP ports instead of 443
}
```

By default, the module puts each interface endpoint in all private subnets and
enables private DNS. Private DNS applies to all resources in the VPC. Thus,
the security group of each endpoint accepts traffic from the full VPC CIDR
block. The `email-smtp` endpoint uses ports 25, 465, 587, 2465, and 2587. All
other interface endpoints use port 443.

During `terraform plan`, the module makes sure that each service name is
correct. Some services are not available in all AZs. The module puts each
endpoint only in the AZs in which its service is available.

The module creates only the endpoints that you add. Some AWS features use
more than one endpoint. For example, Session Manager uses `ssm`,
`ssmmessages`, and `ec2messages`.

Each interface endpoint has an hourly charge for each AZ. To decrease the
cost, set `interface_endpoint_azs` to a subset of the AZs of the VPC:

```hcl
interface_endpoint_azs = ["us-east-1a"]
```

The private subnets in the other AZs can still use the endpoints. But if an AZ
in `interface_endpoint_azs` fails, the endpoints in that AZ are not available.
AWS also charges for data transfer between AZs.

The endpoint policies give access only to principals and resources in your
organization. If you set `org_units`, the policies give access only to
principals in those OUs and in the OUs below them.

CAUTION: If you set `org_units`, the account that owns the VPC must be in one
of those OUs. If it is not, the resources of that account in the VPC cannot
use the endpoints.

These are the exceptions:

- The `email-smtp` endpoint has no endpoint policy.
- The S3 gateway endpoint always gives access to the AWS buckets that
  CloudFormation uses for custom resource and wait condition responses, and to
  the AWS buckets that hold the Amazon Linux package repositories.
- If `ecr.dkr` is true, the S3 gateway endpoint also gives access to the AWS
  bucket that holds ECR image layers.
- If `ssm` is true, the S3 gateway endpoint also gives access to the AWS
  buckets that SSM uses. The `ssm` endpoint also gives principals in your
  organization read access to the AWS public parameters (`/aws/service/*`).
- The `ecr.api` and `ecr.dkr` endpoints let principals in your organization
  pull images from all repositories. AWS and AWS Marketplace sellers own some
  repositories, for example the repositories of the EKS add-ons and of the
  Lambda base images. The endpoints do not let principals push images to
  repositories outside your organization.

The CloudFormation exception is the only one that permits writes outside your
organization. CloudFormation signs the response URLs, so the endpoint policy
cannot limit them to stacks in your organization. A workload in the VPC that
has a response URL from a stack in an external account can send data to that
account. The module accepts this risk. If it is not acceptable to you, monitor
or restrict the egress of your workloads.

The gateway endpoint policies allow the actions that workloads use to read
and write data. They do not allow administration actions, for example to
create a bucket or a table.

### AZ Names and AZ IDs

AWS maps AZ names to physical AZs independently for each account. For example,
`us-east-1a` in the account that owns the VPC can be `us-east-1d` in an account
that uses the shared subnets. AZ IDs, for example `use1-az4`, are the same in
all accounts.

The maps in the outputs and the SSM parameters use the AZ names of the account
that owns the VPC. To identify an AZ in a different account, use the `az_ids`
output, the `az_id` attribute in the `subnets` output, or the `az_ids` SSM
parameter.

### RAM Sharing

The module uses AWS RAM to share the private subnets. By default, it does not
share the public subnets, because a resource in a public subnet gets a public
IP address. To share the public subnets also, set
`share_public_subnets = true`.

By default, the module shares the subnets with the full organization. To share
them only with specific organizational units (OUs), set `org_units`. The share
does not accept principals from outside the organization.

Each value in `org_units` contains the ARN and the path of an OU:

```hcl
org_units = {
  workloads = {
    arn  = "arn:aws:organizations::111111111111:ou/o-a1b2c3d4e5/ou-ab12-11111111"
    path = "o-a1b2c3d4e5/r-ab12/ou-ab12-11111111/"
  }
}
```

The module uses the ARN for the RAM share and the path for the VPC endpoint
policies.

### SSM Parameters

The module writes these SSM parameters under `/{name}/network/`:

- `vpc`: The VPC ID. This value is plain text. All other values are JSON.
- `az_ids`: A map of AZ name to AZ ID.
- `subnets_private`: A map of AZ to private subnet ID.
- `subnets_public`: A map of AZ to public subnet ID.
- `nat_gateway_ips`: A list of the public IP addresses of the NAT gateways.
- `vpc_endpoints`: The IDs, prefix lists, and security groups of the
  endpoints.

The parameters are in the account that owns the VPC. The module does not
share them through AWS RAM, and the accounts that use the shared subnets
cannot read them. This is by design. The parameters are for the tools and
stacks in the account that owns the VPC. Give the values to the other accounts
with the module outputs.

### Logging

- **Flow logs**: The VPC sends logs for all traffic to
  `s3://{logging_bucket_flows}/vpc`.
- **DNS query logs**: Route 53 Resolver sends DNS query logs to
  `s3://{logging_bucket_dns}/route53resolver`.

### Tags

The `tags` variable is mandatory and must contain the `Environment` key. The module applies
these tags to all resources that support tags.

## Upgrade Notes

### Security Group Rules for Interface Endpoints

Older versions of the module use one `aws_security_group_rule` for each
interface endpoint. This version uses one `aws_vpc_security_group_ingress_rule`
for each interface endpoint and private subnet. Terraform cannot move the old
rules to the new resource type.

CAUTION: Do steps 1 to 3 without a pause. Between step 1 and step 3, the
private subnets cannot connect to the interface endpoints.

1. Before you change the module version, remove the old rules. Replace
   `module.vpc` with the address of your module.

   ```sh
   terraform destroy -target='module.vpc.aws_security_group_rule.endpoint_ingress'
   ```

2. Change the module version.
3. Run `terraform apply`.

If you do not do step 1, the first `terraform apply` can fail with
`InvalidPermission.Duplicate`. If this occurs, run `terraform apply` again.

### VPC-Wide Access to Interface Endpoints

Older versions of the module use one ingress rule for each interface endpoint
and private subnet. This version uses one ingress rule for each interface
endpoint. The rule allows the full VPC CIDR block.

When you upgrade, Terraform deletes the old rules and creates the new rules.
For a short time during `terraform apply`, resources can fail to connect to
the interface endpoints.

### Private Default Route Table

In older versions of the module, the default route table of the VPC is the
public route table. In this version, the default route table is private and
the public subnets use a new route table.

When you upgrade, Terraform makes these changes:

- It creates the public route table and its default route.
- It changes the target of the default route in the default route table from
  the internet gateway to the NAT gateway in the first AZ.
- It changes the route table association of each public subnet.
- It adds the default route table to the gateway endpoints.

Terraform does not replace subnets, NAT gateways, or endpoints. For a short
time during `terraform apply`, the public subnets can have no route to the
internet. During that time, the NAT gateways cannot send traffic.

The `public_route_table_id` output now contains the ID of the new route
table. The new `default_route_table_id` output contains the ID of the default
route table.

### Changes to Variables, Outputs, and Parameters

This version has these changes that are not compatible with older versions:

- The `natgw_per_subnet` variable has the new name `natgw_per_az`.
- The `endpoint_security_groups` output has the new name `vpc_endpoints`.
- The `tags` variable has no default value.
- The `vpc` SSM parameter contains the VPC ID as plain text. Older versions
  put the VPC ID in JSON quotes. Change each consumer that decodes the value
  as JSON.

### Sequence of the AZs

In older versions of the module, the sequence of the `azs` list sets the CIDR
blocks of the subnets. In this version, `azs` is a set and the module uses the
alphabetical order of the AZs.

CAUTION: If your `azs` list is not in alphabetical order, do not upgrade a VPC
that contains resources. Terraform replaces the subnets of the AZs that move,
and it cannot delete a subnet that contains resources. Make sure that
`terraform plan` does not replace subnets before you apply.

### Sharing of the Public Subnets

Older versions of the module share the public subnets. This version shares
only the private subnets by default.

When you upgrade, Terraform removes the public subnets from the RAM share
unless you set `share_public_subnets = true`. If accounts have resources in
the shared public subnets, set this variable before you upgrade.

### Endpoint Policies for Organizational Units

Older versions of the module give all principals in the organization access
to the VPC endpoints. In this version, if you set `org_units`, only the
principals in those OUs have access. The `path` attribute of each OU must be
the full path, for example `o-a1b2c3d4e5/r-ab12/ou-ab12-11111111/`.

The account that owns the VPC must be in one of the OUs to use the endpoints.

### Network Interfaces of the NAT Gateways and Endpoints

Terraform does not replace the NAT gateways or the Elastic IP addresses. For
each interface endpoint, make sure that `terraform plan` shows no change to
the subnets. The module now removes a subnet from an endpoint if the service
is not available in the AZ of that subnet.

# Generated Documentation

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.10.0, < 2.0.0 |
| <a name="requirement_aws"></a> [aws](#requirement\_aws) | >= 6.0, < 7.0 |

## Providers

| Name | Version |
| ---- | ------- |
| <a name="provider_aws"></a> [aws](#provider\_aws) | 6.66.0 |

## Modules

No modules.

## Resources

| Name | Type |
| ---- | ---- |
| [aws_default_route_table.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/default_route_table) | resource |
| [aws_default_security_group.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/default_security_group) | resource |
| [aws_eip.nat_gateway](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/eip) | resource |
| [aws_flow_log.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/flow_log) | resource |
| [aws_internet_gateway.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/internet_gateway) | resource |
| [aws_nat_gateway.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/nat_gateway) | resource |
| [aws_network_acl.private](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/network_acl) | resource |
| [aws_network_acl_rule.private_egress_allow_all](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/network_acl_rule) | resource |
| [aws_network_acl_rule.private_ingress_allow_icmp](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/network_acl_rule) | resource |
| [aws_network_acl_rule.private_ingress_allow_return_traffic_tcp](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/network_acl_rule) | resource |
| [aws_network_acl_rule.private_ingress_allow_return_traffic_udp](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/network_acl_rule) | resource |
| [aws_network_acl_rule.private_ingress_allow_vpc](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/network_acl_rule) | resource |
| [aws_ram_principal_association.vpc](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/ram_principal_association) | resource |
| [aws_ram_resource_association.subnet_private](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/ram_resource_association) | resource |
| [aws_ram_resource_association.subnet_public](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/ram_resource_association) | resource |
| [aws_ram_resource_share.vpc](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/ram_resource_share) | resource |
| [aws_route.default_nat_gateway](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/route) | resource |
| [aws_route.private_nat_gateway](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/route) | resource |
| [aws_route.public](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/route) | resource |
| [aws_route53_resolver_query_log_config.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/route53_resolver_query_log_config) | resource |
| [aws_route53_resolver_query_log_config_association.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/route53_resolver_query_log_config_association) | resource |
| [aws_route_table.private](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/route_table) | resource |
| [aws_route_table.public](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/route_table) | resource |
| [aws_route_table_association.private_subnets](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/route_table_association) | resource |
| [aws_route_table_association.public_subnets](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/route_table_association) | resource |
| [aws_security_group.interface_endpoint](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/security_group) | resource |
| [aws_ssm_parameter.az_ids](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/ssm_parameter) | resource |
| [aws_ssm_parameter.endpoints](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/ssm_parameter) | resource |
| [aws_ssm_parameter.nat_gateway_ips](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/ssm_parameter) | resource |
| [aws_ssm_parameter.subnets_private](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/ssm_parameter) | resource |
| [aws_ssm_parameter.subnets_public](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/ssm_parameter) | resource |
| [aws_ssm_parameter.vpc](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/ssm_parameter) | resource |
| [aws_subnet.private](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/subnet) | resource |
| [aws_subnet.public](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/subnet) | resource |
| [aws_vpc.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc) | resource |
| [aws_vpc_endpoint.gateway_dynamodb](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_endpoint) | resource |
| [aws_vpc_endpoint.gateway_s3](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_endpoint) | resource |
| [aws_vpc_endpoint.interface](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_endpoint) | resource |
| [aws_vpc_security_group_ingress_rule.email_smtp](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_ingress_rule) | resource |
| [aws_vpc_security_group_ingress_rule.interface_endpoint](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_ingress_rule) | resource |
| [aws_availability_zones.available](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/availability_zones) | data source |
| [aws_iam_policy_document.endpoint_gateway_dynamodb](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.endpoint_gateway_s3](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.interface_endpoints](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_organizations_organization.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/organizations_organization) | data source |
| [aws_partition.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/partition) | data source |
| [aws_region.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/region) | data source |
| [aws_vpc_endpoint_service.interface](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/vpc_endpoint_service) | data source |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_azs"></a> [azs](#input\_azs) | Availability Zones (AZs) to use. If the set is empty, the module uses all available AZs in the region. The module puts the AZs in alphabetical order to calculate the CIDR blocks of the subnets. | `set(string)` | `[]` | no |
| <a name="input_endpoints"></a> [endpoints](#input\_endpoints) | Interface VPC endpoints to create. Each key is an AWS service name, for example ecr.dkr or ssm. The module always creates the S3 and DynamoDB gateway endpoints, so it ignores the s3 and dynamodb keys. If ecr.dkr or ssm is true, the S3 gateway endpoint policy also gives access to the AWS buckets of that service. | `map(bool)` | `{}` | no |
| <a name="input_interface_endpoint_azs"></a> [interface\_endpoint\_azs](#input\_interface\_endpoint\_azs) | Availability Zones (AZs) in which the module creates the network interfaces of the interface VPC endpoints. Each value must be an AZ that the VPC uses. If the set is empty, the module uses all AZs of the VPC. The module ignores an AZ for a service that is not available in that AZ. Each endpoint has an hourly charge for each AZ. Resources in the other AZs can still use the endpoints. | `set(string)` | `[]` | no |
| <a name="input_ipv4_cidr_block"></a> [ipv4\_cidr\_block](#input\_ipv4\_cidr\_block) | CIDR block for the VPC. | `string` | `"10.128.0.0/16"` | no |
| <a name="input_logging_bucket_dns"></a> [logging\_bucket\_dns](#input\_logging\_bucket\_dns) | Name of the S3 bucket for Route 53 DNS query logs. | `string` | n/a | yes |
| <a name="input_logging_bucket_flows"></a> [logging\_bucket\_flows](#input\_logging\_bucket\_flows) | Name of the S3 bucket for VPC flow logs. | `string` | n/a | yes |
| <a name="input_name"></a> [name](#input\_name) | The name of the VPC. | `string` | n/a | yes |
| <a name="input_natgw_per_az"></a> [natgw\_per\_az](#input\_natgw\_per\_az) | If true, the module creates one NAT gateway in each AZ. If false, the module creates one NAT gateway in the first AZ, and all private subnets use it. | `bool` | `true` | no |
| <a name="input_org_units"></a> [org\_units](#input\_org\_units) | Organizational units (OUs) to share the subnets with. Each value contains the ARN and the path of an OU. The path has the format o-a1b2c3d4e5/r-ab12/ou-ab12-11111111/. The VPC endpoint policies give access only to principals in these OUs and in the OUs below them. If the map is empty, the module shares the subnets with the full organization. | <pre>map(<br/>    object({<br/>      arn  = string<br/>      path = string<br/>    })<br/>  )</pre> | `{}` | no |
| <a name="input_share_public_subnets"></a> [share\_public\_subnets](#input\_share\_public\_subnets) | If true, the module also shares the public subnets. If false, the module shares only the private subnets. | `bool` | `false` | no |
| <a name="input_tags"></a> [tags](#input\_tags) | Tags to apply to all resources that support tags. The map must contain the Environment key. | `map(string)` | n/a | yes |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_az_ids"></a> [az\_ids](#output\_az\_ids) | Map of AZ name to AZ ID. AZ names are different in each account, but AZ IDs are the same in all accounts. Use the AZ IDs to identify the AZs in the accounts that you share the subnets with. |
| <a name="output_azs"></a> [azs](#output\_azs) | List of availability zones used by this VPC |
| <a name="output_default_route_table_id"></a> [default\_route\_table\_id](#output\_default\_route\_table\_id) | ID of the default route table of the VPC. This route table is private and uses the NAT gateway in the first AZ |
| <a name="output_internet_gateway_id"></a> [internet\_gateway\_id](#output\_internet\_gateway\_id) | ID of the Internet Gateway |
| <a name="output_nat_gateway_ids"></a> [nat\_gateway\_ids](#output\_nat\_gateway\_ids) | Map of AZ to NAT Gateway ID |
| <a name="output_nat_gateway_ips"></a> [nat\_gateway\_ips](#output\_nat\_gateway\_ips) | Public IPs of the NAT gateways |
| <a name="output_private_route_table_ids"></a> [private\_route\_table\_ids](#output\_private\_route\_table\_ids) | Map of AZ to private route table ID |
| <a name="output_public_route_table_id"></a> [public\_route\_table\_id](#output\_public\_route\_table\_id) | ID of the public route table |
| <a name="output_ssm_az_ids"></a> [ssm\_az\_ids](#output\_ssm\_az\_ids) | ARN of the SSM parameter containing the map of AZ name to AZ ID |
| <a name="output_ssm_endpoints"></a> [ssm\_endpoints](#output\_ssm\_endpoints) | ARN of the SSM parameter containing the VPC endpoint configuration |
| <a name="output_ssm_nat_gateway_ips"></a> [ssm\_nat\_gateway\_ips](#output\_ssm\_nat\_gateway\_ips) | ARN of the SSM parameter containing the NAT Gateway IPs |
| <a name="output_ssm_subnets_private"></a> [ssm\_subnets\_private](#output\_ssm\_subnets\_private) | ARN of the SSM parameter containing the private subnets |
| <a name="output_ssm_subnets_public"></a> [ssm\_subnets\_public](#output\_ssm\_subnets\_public) | ARN of the SSM parameter containing the public subnets |
| <a name="output_ssm_vpc"></a> [ssm\_vpc](#output\_ssm\_vpc) | ARN of the SSM parameter containing the VPC ID |
| <a name="output_subnets"></a> [subnets](#output\_subnets) | Private and public subnets: map of AZ name to subnet ID, ARN and AZ ID |
| <a name="output_vpc_arn"></a> [vpc\_arn](#output\_vpc\_arn) | ARN of the VPC |
| <a name="output_vpc_cidr_block"></a> [vpc\_cidr\_block](#output\_vpc\_cidr\_block) | The CIDR block of the VPC |
| <a name="output_vpc_endpoints"></a> [vpc\_endpoints](#output\_vpc\_endpoints) | Gateway and interface VPC endpoints: IDs, prefix lists and security group IDs |
| <a name="output_vpc_id"></a> [vpc\_id](#output\_vpc\_id) | ID of the VPC |
<!-- END_TF_DOCS -->
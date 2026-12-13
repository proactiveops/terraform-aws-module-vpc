mock_provider "aws" {
  mock_data "aws_availability_zones" {
    defaults = {
      names = ["ap-southeast-2a", "ap-southeast-2b", "ap-southeast-2c"]
    }
  }

  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }

  mock_data "aws_organizations_organization" {
    defaults = {
      arn = "arn:aws:organizations::123456789012:organization/o-exampleorg"
      id  = "o-exampleorg"
    }
  }

  mock_data "aws_partition" {
    defaults = {
      partition = "aws"
    }
  }

  mock_data "aws_region" {
    defaults = {
      region = "ap-southeast-2"
    }
  }

  mock_data "aws_vpc_endpoint_service" {
    defaults = {
      availability_zones = ["ap-southeast-2a", "ap-southeast-2b"]
      service_name       = "com.amazonaws.ap-southeast-2.mock"
    }
  }
}

variables {
  name                 = "test"
  logging_bucket_dns   = "dns-logs"
  logging_bucket_flows = "flow-logs"

  tags = {
    Environment = "test"
  }
}

run "default_subnet_layout" {
  command = plan

  assert {
    condition     = aws_subnet.private["ap-southeast-2a"].cidr_block == "10.128.0.0/20"
    error_message = "The first private subnet must be the first /20 of the lower half."
  }

  assert {
    condition     = aws_subnet.private["ap-southeast-2c"].cidr_block == "10.128.32.0/20"
    error_message = "The third private subnet must be the third /20 of the lower half."
  }

  assert {
    condition     = aws_subnet.public["ap-southeast-2a"].cidr_block == "10.128.128.0/20"
    error_message = "The first public subnet must be the first /20 of the upper half."
  }

  assert {
    condition     = length(aws_subnet.private) == 3 && length(aws_subnet.public) == 3
    error_message = "The module must create one private and one public subnet in each AZ."
  }
}

run "custom_cidr_and_azs" {
  command = plan

  variables {
    azs             = ["ap-southeast-2b"]
    ipv4_cidr_block = "10.0.0.0/20"
  }

  assert {
    condition     = keys(aws_subnet.private) == ["ap-southeast-2b"]
    error_message = "The module must use only the AZs in var.azs."
  }

  assert {
    condition     = aws_subnet.private["ap-southeast-2b"].cidr_block == "10.0.0.0/24"
    error_message = "A /20 VPC must get /24 subnets."
  }

  assert {
    condition     = aws_subnet.public["ap-southeast-2b"].cidr_block == "10.0.8.0/24"
    error_message = "Public subnets must start at the upper half of the VPC CIDR block."
  }
}

run "nat_gateway_per_az" {
  command = plan

  assert {
    condition     = length(aws_nat_gateway.this) == 3
    error_message = "By default, the module must create one NAT gateway in each AZ."
  }

  assert {
    condition     = keys(aws_route.private_nat_gateway) == ["ap-southeast-2a", "ap-southeast-2b", "ap-southeast-2c"]
    error_message = "Each private route table must have a default route to a NAT gateway."
  }
}

run "single_nat_gateway" {
  command = plan

  variables {
    natgw_per_subnet = false
  }

  assert {
    condition     = keys(aws_nat_gateway.this) == ["ap-southeast-2a"]
    error_message = "With natgw_per_subnet = false, the module must create one NAT gateway in the first AZ."
  }

  assert {
    condition     = length(aws_route.private_nat_gateway) == 3
    error_message = "All private subnets must still get a default route."
  }
}

run "endpoint_selection" {
  command = plan

  variables {
    endpoints = {
      "dynamodb"   = true
      "ecr.dkr"    = true
      "email-smtp" = true
      "s3"         = true
      "sqs"        = false
      "ssm"        = true
    }
  }

  assert {
    condition     = keys(aws_vpc_endpoint.interface) == ["ecr.dkr", "email-smtp", "ssm"]
    error_message = "Only enabled endpoints, other than s3 and dynamodb, must become interface endpoints."
  }

  assert {
    condition     = keys(aws_vpc_security_group_ingress_rule.interface_endpoint) == ["ecr.dkr", "email-smtp", "ssm"]
    error_message = "Each interface endpoint must get one ingress rule."
  }

  assert {
    condition     = aws_vpc_security_group_ingress_rule.interface_endpoint["email-smtp"].from_port == 587
    error_message = "The email-smtp endpoint must use port 587."
  }

  assert {
    condition     = aws_vpc_security_group_ingress_rule.interface_endpoint["ssm"].from_port == 443
    error_message = "Interface endpoints other than email-smtp must use port 443."
  }

  assert {
    condition     = aws_vpc_security_group_ingress_rule.interface_endpoint["ssm"].cidr_ipv4 == "10.128.0.0/16"
    error_message = "Each ingress rule must allow the CIDR block of the VPC."
  }

  assert {
    condition = toset([for s in data.aws_iam_policy_document.endpoint_gateway_s3.statement : s.sid]) == toset([
      "AccessAmazonLinuxBuckets",
      "AccessCloudFormationBuckets",
      "AccessECRBuckets",
      "AccessSSMBuckets",
      "AllowOrgBuckets",
    ])
    error_message = "The S3 gateway endpoint policy must include the ECR and SSM statements."
  }

  assert {
    condition = [for s in data.aws_iam_policy_document.interface_endpoints["ssm"].statement : s.sid] == [
      "AllowOrgResources",
      "AccessAWSPublicParameters",
    ]
    error_message = "The ssm endpoint policy must give access to the AWS public parameters."
  }

  assert {
    condition = [for s in data.aws_iam_policy_document.interface_endpoints["ecr.dkr"].statement : s.sid] == [
      "AllowOrgResources",
      "PullImagesFromExternalRepositories",
    ]
    error_message = "The ecr.dkr endpoint policy must let principals pull images from repositories outside the organization."
  }

  assert {
    condition     = [for s in data.aws_iam_policy_document.interface_endpoints["email-smtp"].statement : s.sid] == ["AllowOrgResources"]
    error_message = "Only the ssm and ECR endpoint policies must have exceptions."
  }

  assert {
    condition     = keys(aws_vpc_security_group_ingress_rule.email_smtp) == ["2465", "25", "2587", "465"]
    error_message = "The email-smtp endpoint must accept connections on all SMTP ports of Amazon SES."
  }

  assert {
    condition     = !contains(data.aws_iam_policy_document.endpoint_gateway_s3.statement[0].actions, "s3:UploadPart")
    error_message = "The S3 gateway endpoint policy must contain only IAM actions."
  }
}

run "gateway_endpoints_only" {
  command = plan

  assert {
    condition     = length(aws_vpc_endpoint.interface) == 0
    error_message = "By default, the module must not create interface endpoints."
  }

  assert {
    condition = [for s in data.aws_iam_policy_document.endpoint_gateway_s3.statement : s.sid] == [
      "AllowOrgBuckets",
      "AccessCloudFormationBuckets",
      "AccessAmazonLinuxBuckets",
    ]
    error_message = "By default, the S3 gateway endpoint policy must allow organization buckets and the AWS buckets for CloudFormation and Amazon Linux."
  }
}

run "environment_tag_required" {
  command = plan

  variables {
    tags = {
      Owner = "platform"
    }
  }

  expect_failures = [
    var.tags,
  ]
}

run "interface_endpoints_in_all_azs" {
  command = plan

  variables {
    endpoints = {
      "ssm" = true
    }
  }

  assert {
    condition     = length(local.interface_endpoint_azs) == 3
    error_message = "By default, the interface endpoints must use all AZs of the VPC."
  }

  assert {
    condition     = length(local.interface_endpoint_subnet_ids["ssm"]) == 2
    error_message = "An interface endpoint must use only the AZs in which the service is available."
  }
}

run "interface_endpoints_in_one_az" {
  command = plan

  variables {
    interface_endpoint_azs = ["ap-southeast-2b"]

    endpoints = {
      "ssm" = true
    }
  }

  assert {
    condition     = tolist(local.interface_endpoint_azs) == tolist(["ap-southeast-2b"])
    error_message = "The interface endpoints must use only the AZs in interface_endpoint_azs."
  }

  assert {
    condition     = aws_vpc_security_group_ingress_rule.interface_endpoint["ssm"].cidr_ipv4 == "10.128.0.0/16"
    error_message = "The subnets in all AZs must keep access to the interface endpoints."
  }
}

run "interface_endpoint_az_must_be_in_vpc" {
  command = plan

  variables {
    azs                    = ["ap-southeast-2a"]
    interface_endpoint_azs = ["ap-southeast-2b"]

    endpoints = {
      "ssm" = true
    }
  }

  expect_failures = [
    aws_vpc_endpoint.interface,
  ]
}

run "default_route_table_is_private" {
  command = plan

  variables {
    natgw_per_subnet = false
  }

  assert {
    condition     = aws_default_route_table.this.tags["Network"] == "Private"
    error_message = "The default route table must be a private route table."
  }

  assert {
    condition     = aws_route.default_nat_gateway.destination_cidr_block == "0.0.0.0/0" && aws_route.public.destination_cidr_block == "0.0.0.0/0"
    error_message = "The default route table and the public route table must each have a default route."
  }

  assert {
    condition     = length(aws_route_table_association.public_subnets) == 3
    error_message = "Each public subnet must have an association with the public route table."
  }
}

run "interface_endpoint_service_must_be_in_an_az" {
  command = plan

  variables {
    interface_endpoint_azs = ["ap-southeast-2c"]

    endpoints = {
      "ssm" = true
    }
  }

  expect_failures = [
    aws_vpc_endpoint.interface,
  ]
}

run "azs_are_sorted" {
  command = plan

  variables {
    azs = ["ap-southeast-2c", "ap-southeast-2a"]
  }

  assert {
    condition     = aws_subnet.private["ap-southeast-2a"].cidr_block == "10.128.0.0/20" && aws_subnet.private["ap-southeast-2c"].cidr_block == "10.128.16.0/20"
    error_message = "The alphabetical order of the AZs must set the CIDR blocks of the subnets."
  }

  assert {
    condition     = keys(aws_nat_gateway.this) == ["ap-southeast-2a", "ap-southeast-2c"]
    error_message = "The module must create a NAT gateway in each AZ."
  }
}

run "cidr_block_too_small" {
  command = plan

  variables {
    ipv4_cidr_block = "10.0.0.0/25"
  }

  expect_failures = [
    var.ipv4_cidr_block,
  ]
}

run "share_with_organization" {
  command = plan

  assert {
    condition     = keys(aws_ram_principal_association.vpc) == ["arn:aws:organizations::123456789012:organization/o-exampleorg"]
    error_message = "By default, the module must share the subnets with the full organization."
  }

  assert {
    condition     = length(aws_ram_resource_association.subnet_private) == 3 && length(aws_ram_resource_association.subnet_public) == 0
    error_message = "By default, the module must share only the private subnets."
  }

  assert {
    condition     = local.endpoint_principal_condition.variable == "aws:PrincipalOrgID" && local.endpoint_principal_condition.values == tolist(["o-exampleorg"])
    error_message = "By default, the endpoint policies must give access to the principals of the organization."
  }
}

run "share_with_org_units" {
  command = plan

  variables {
    share_public_subnets = true

    org_units = {
      workloads = {
        arn  = "arn:aws:organizations::123456789012:ou/o-a1b2c3d4e5/ou-ab12-11111111"
        path = "o-a1b2c3d4e5/r-ab12/ou-ab12-11111111/"
      }
      sandbox = {
        arn  = "arn:aws:organizations::123456789012:ou/o-a1b2c3d4e5/ou-ab12-22222222"
        path = "o-a1b2c3d4e5/r-ab12/ou-ab12-22222222"
      }
    }
  }

  assert {
    condition = keys(aws_ram_principal_association.vpc) == [
      "arn:aws:organizations::123456789012:ou/o-a1b2c3d4e5/ou-ab12-11111111",
      "arn:aws:organizations::123456789012:ou/o-a1b2c3d4e5/ou-ab12-22222222",
    ]
    error_message = "The module must share the subnets only with the OUs in org_units."
  }

  assert {
    condition     = length(aws_ram_resource_association.subnet_public) == 3
    error_message = "With share_public_subnets = true, the module must share the public subnets."
  }

  assert {
    condition     = local.endpoint_principal_condition.test == "ForAnyValue:StringLike" && local.endpoint_principal_condition.variable == "aws:PrincipalOrgPaths"
    error_message = "The endpoint policies must give access only to the principals in the OUs."
  }

  assert {
    condition = local.endpoint_principal_condition.values == tolist([
      "o-a1b2c3d4e5/r-ab12/ou-ab12-11111111/*",
      "o-a1b2c3d4e5/r-ab12/ou-ab12-22222222/*",
    ])
    error_message = "Each OU path must end with /* to include the OUs below it."
  }
}

run "org_unit_path_format" {
  command = plan

  variables {
    org_units = {
      workloads = {
        arn  = "arn:aws:organizations::123456789012:ou/o-a1b2c3d4e5/ou-ab12-11111111"
        path = "ou-ab12-11111111"
      }
    }
  }

  expect_failures = [
    var.org_units,
  ]
}

run "private_network_acl" {
  command = plan

  assert {
    condition     = aws_network_acl_rule.private_ingress_allow_icmp.protocol == "icmp" && aws_network_acl_rule.private_ingress_allow_icmp.egress == false
    error_message = "The private network ACL must allow inbound ICMP."
  }

  assert {
    condition     = aws_network_acl_rule.private_ingress_allow_return_traffic_tcp.from_port == 1024 && aws_network_acl_rule.private_ingress_allow_return_traffic_tcp.to_port == 65535
    error_message = "The private network ACL must allow the return traffic from the NAT gateways."
  }
}

locals {
  interface_endpoint_azs = length(var.interface_endpoint_azs) == 0 ? toset(local.azs) : var.interface_endpoint_azs

  interface_endpoints = toset([for k, v in var.endpoints : k if k != "s3" && k != "dynamodb" && v == true])

  # Not all services are available in all AZs.
  interface_endpoint_subnet_ids = {
    for service in local.interface_endpoints : service => [
      for az, subnet in aws_subnet.private : subnet.id
      if contains(local.interface_endpoint_azs, az) && contains(data.aws_vpc_endpoint_service.interface[service].availability_zones, az)
    ]
  }

  # Port 587 is in aws_vpc_security_group_ingress_rule.interface_endpoint.
  email_smtp_extra_ports = contains(local.interface_endpoints, "email-smtp") ? toset(["25", "465", "2465", "2587"]) : toset([])

  # CloudFormation uses the region name without hyphens in the name of the custom resource bucket.
  region_compact = replace(data.aws_region.current.region, "-", "")

  vpc_endpoints_interface = {
    for service, endpoint in aws_vpc_endpoint.interface : service => {
      id                = endpoint.id,
      security_group_id = aws_security_group.interface_endpoint[service].id
    }
  }
  vpc_endpoints_gateway = {
    s3       = { id = aws_vpc_endpoint.gateway_s3.id, prefix_list = aws_vpc_endpoint.gateway_s3.prefix_list_id }
    dynamodb = { id = aws_vpc_endpoint.gateway_dynamodb.id, prefix_list = aws_vpc_endpoint.gateway_dynamodb.prefix_list_id }
  }
}

resource "aws_vpc_endpoint" "gateway_dynamodb" {
  vpc_id          = aws_vpc.this.id
  policy          = data.aws_iam_policy_document.endpoint_gateway_dynamodb.json
  service_name    = "com.amazonaws.${data.aws_region.current.region}.dynamodb"
  route_table_ids = local.gateway_endpoint_route_table_ids

  tags = merge(
    var.tags,
    {
      Name = "${var.name}-dynamodb"
    },
  )
}

data "aws_iam_policy_document" "endpoint_gateway_dynamodb" {
  statement {
    sid = "AllowOrgTables"

    actions = [
      "dynamodb:BatchGetItem",
      "dynamodb:BatchWriteItem",
      "dynamodb:ConditionCheckItem",
      "dynamodb:DeleteItem",
      "dynamodb:DescribeTable",
      "dynamodb:DescribeTimeToLive",
      "dynamodb:GetItem",
      "dynamodb:ListTables",
      "dynamodb:PartiQLDelete",
      "dynamodb:PartiQLInsert",
      "dynamodb:PartiQLSelect",
      "dynamodb:PartiQLUpdate",
      "dynamodb:PutItem",
      "dynamodb:Query",
      "dynamodb:Scan",
      "dynamodb:UpdateItem",
    ]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "aws:ResourceOrgID"
      values = [
        data.aws_organizations_organization.this.id,
      ]
    }

    condition {
      test     = local.endpoint_principal_condition.test
      variable = local.endpoint_principal_condition.variable
      values   = local.endpoint_principal_condition.values
    }

    principals {
      type        = "*"
      identifiers = ["*"]
    }
  }
}

resource "aws_vpc_endpoint" "gateway_s3" {
  vpc_id       = aws_vpc.this.id
  policy       = data.aws_iam_policy_document.endpoint_gateway_s3.json
  service_name = "com.amazonaws.${data.aws_region.current.region}.s3"

  route_table_ids = local.gateway_endpoint_route_table_ids

  tags = merge(
    var.tags,
    {
      Name = "${var.name}-s3"
    },
  )
}

data "aws_iam_policy_document" "endpoint_gateway_s3" {
  statement {
    sid = "AllowOrgBuckets"

    actions = [
      "s3:AbortMultipartUpload",
      "s3:DeleteObject",
      "s3:DeleteObjectTagging",
      "s3:DeleteObjectVersion",
      "s3:GetBucketLocation",
      "s3:GetObject",
      "s3:GetObjectAttributes",
      "s3:GetObjectTagging",
      "s3:GetObjectVersion",
      "s3:GetObjectVersionAttributes",
      "s3:GetObjectVersionTagging",
      "s3:ListAllMyBuckets",
      "s3:ListBucket",
      "s3:ListBucketMultipartUploads",
      "s3:ListBucketVersions",
      "s3:ListMultipartUploadParts",
      "s3:PutObject",
      "s3:PutObjectTagging",
    ]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "aws:ResourceOrgID"
      values = [
        data.aws_organizations_organization.this.id,
      ]
    }

    condition {
      test     = local.endpoint_principal_condition.test
      variable = local.endpoint_principal_condition.variable
      values   = local.endpoint_principal_condition.values
    }

    principals {
      type        = "*"
      identifiers = ["*"]
    }
  }

  statement {
    # Lambda-backed custom resources and wait conditions send their response to AWS owned buckets
    # with a presigned URL. The request has no principal from the organization.
    sid = "AccessCloudFormationBuckets"

    actions = [
      "s3:PutObject",
    ]
    resources = [
      "arn:aws:s3:::cloudformation-custom-resource-response-${local.region_compact}/*",
      "arn:aws:s3:::cloudformation-waitcondition-${data.aws_region.current.region}/*",
    ]

    principals {
      type        = "*"
      identifiers = ["*"]
    }
  }

  statement {
    # Amazon Linux package repositories are in AWS owned buckets. The requests are not signed.
    sid = "AccessAmazonLinuxBuckets"

    actions = [
      "s3:GetObject",
    ]
    resources = [
      "arn:aws:s3:::al2023-repos-${data.aws_region.current.region}-de612dc2/*",
      "arn:aws:s3:::amazonlinux-2-repos-${data.aws_region.current.region}/*",
    ]

    principals {
      type        = "*"
      identifiers = ["*"]
    }
  }

  dynamic "statement" {
    # ECR serves image layers from an AWS owned bucket outside the organization.
    for_each = lookup(var.endpoints, "ecr.dkr", false) ? [0] : []

    content {
      sid = "AccessECRBuckets"

      actions = [
        "s3:GetObject",
      ]
      resources = [
        "arn:aws:s3:::prod-${data.aws_region.current.region}-starport-layer-bucket/*",
      ]

      principals {
        type        = "*"
        identifiers = ["*"]
      }
    }
  }

  dynamic "statement" {
    # SSM agents download packages and documents from AWS owned buckets outside the organization.
    for_each = lookup(var.endpoints, "ssm", false) ? [0] : []

    content {
      sid = "AccessSSMBuckets"

      actions = [
        "s3:GetObject",
      ]
      resources = [
        "arn:aws:s3:::amazon-ssm-packages-${data.aws_region.current.region}/*",
        "arn:aws:s3:::amazon-ssm-${data.aws_region.current.region}/*",
        "arn:aws:s3:::aws-patchmanager-macos-${data.aws_region.current.region}/*",
        "arn:aws:s3:::aws-ssm-document-attachments-${data.aws_region.current.region}/*",
        "arn:aws:s3:::aws-ssm-${data.aws_region.current.region}/*",
        "arn:aws:s3:::aws-windows-downloads-${data.aws_region.current.region}/*",
        "arn:aws:s3:::patch-baseline-snapshot-${data.aws_region.current.region}/*",
        "arn:aws:s3:::${data.aws_region.current.region}-birdwatcher-prod/*",
      ]

      principals {
        type        = "*"
        identifiers = ["*"]
      }
    }
  }
}

# This lookup finds a service name that is not correct at plan time, and gives the AZs of each service.
data "aws_vpc_endpoint_service" "interface" {
  for_each = local.interface_endpoints

  service      = each.value
  service_type = "Interface"
}

resource "aws_vpc_endpoint" "interface" {
  for_each = local.interface_endpoints

  vpc_id              = aws_vpc.this.id
  subnet_ids          = local.interface_endpoint_subnet_ids[each.key]
  policy              = each.key == "email-smtp" ? null : data.aws_iam_policy_document.interface_endpoints[each.value].json
  service_name        = data.aws_vpc_endpoint_service.interface[each.key].service_name
  vpc_endpoint_type   = "Interface"
  security_group_ids  = [aws_security_group.interface_endpoint[each.key].id]
  private_dns_enabled = true

  tags = merge(
    var.tags,
    {
      Name = "${var.name}-${replace(each.key, ".", "-")}"
    },
  )

  lifecycle {
    precondition {
      condition     = length(setsubtract(local.interface_endpoint_azs, local.azs)) == 0
      error_message = "Each AZ in interface_endpoint_azs must be an AZ that the VPC uses."
    }

    precondition {
      condition     = length(setintersection(local.interface_endpoint_azs, data.aws_vpc_endpoint_service.interface[each.key].availability_zones)) > 0
      error_message = "The ${each.key} service is not available in the AZs of the interface endpoints."
    }
  }
}

data "aws_iam_policy_document" "interface_endpoints" {
  # Need to use the variable instead of aws_vpc_endpoint.interface resource to avoid circular dependencies
  for_each = local.interface_endpoints

  statement {
    sid = "AllowOrgResources"

    actions   = ["*"]
    resources = ["*"]

    principals {
      type        = "*" # Allow all principals, not just IAM principals
      identifiers = ["*"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:ResourceOrgID"
      values = [
        data.aws_organizations_organization.this.id,
      ]
    }

    condition {
      test     = local.endpoint_principal_condition.test
      variable = local.endpoint_principal_condition.variable
      values   = local.endpoint_principal_condition.values
    }
  }

  dynamic "statement" {
    # AWS and AWS Marketplace sellers own some repositories, for example the repositories of the
    # EKS add-ons and of the Lambda base images. These repositories are outside the organization.
    for_each = contains(["ecr.api", "ecr.dkr"], each.key) ? [0] : []

    content {
      sid = "PullImagesFromExternalRepositories"

      actions = [
        "ecr:BatchCheckLayerAvailability",
        "ecr:BatchGetImage",
        "ecr:GetAuthorizationToken",
        "ecr:GetDownloadUrlForLayer",
      ]
      resources = ["*"]

      principals {
        type        = "*"
        identifiers = ["*"]
      }

      condition {
        test     = local.endpoint_principal_condition.test
        variable = local.endpoint_principal_condition.variable
        values   = local.endpoint_principal_condition.values
      }
    }
  }

  dynamic "statement" {
    # AWS owns the public parameters, for example the IDs of the latest AMIs.
    for_each = each.key == "ssm" ? [0] : []

    content {
      sid = "AccessAWSPublicParameters"

      actions = [
        "ssm:GetParameter",
        "ssm:GetParameters",
        "ssm:GetParametersByPath",
      ]
      resources = [
        "arn:${data.aws_partition.current.partition}:ssm:${data.aws_region.current.region}::parameter/aws/service/*",
      ]

      principals {
        type        = "*"
        identifiers = ["*"]
      }

      condition {
        test     = local.endpoint_principal_condition.test
        variable = local.endpoint_principal_condition.variable
        values   = local.endpoint_principal_condition.values
      }
    }
  }
}

resource "aws_security_group" "interface_endpoint" {
  # Need to use the variable instead of aws_vpc_endpoint.interface resource to avoid circular dependencies
  for_each = local.interface_endpoints

  name        = "vpce-${var.name}-${replace(each.value, ".", "-")}"
  description = "VPC endpoint for accessing ${each.value}"

  vpc_id = aws_vpc.this.id

  tags = merge(
    var.tags,
    {
      Name = "vpce-${var.name}-${replace(each.value, ".", "-")}"
    },
  )
}

resource "aws_vpc_security_group_ingress_rule" "interface_endpoint" {
  for_each = local.interface_endpoints

  security_group_id = aws_security_group.interface_endpoint[each.key].id
  description       = "Connect to ${each.key} endpoint from the VPC"

  # Private DNS sends all resources in the VPC to the endpoint, so all subnets must have access.
  cidr_ipv4   = aws_vpc.this.cidr_block
  from_port   = each.key == "email-smtp" ? 587 : 443
  ip_protocol = "tcp"
  to_port     = each.key == "email-smtp" ? 587 : 443

  tags = merge(
    var.tags,
    {
      Name = "vpce-${var.name}-${replace(each.key, ".", "-")}"
    },
  )
}

# Amazon SES accepts SMTP connections on more than one port.
resource "aws_vpc_security_group_ingress_rule" "email_smtp" {
  for_each = local.email_smtp_extra_ports

  security_group_id = aws_security_group.interface_endpoint["email-smtp"].id
  description       = "Connect to email-smtp endpoint from the VPC on port ${each.value}"

  cidr_ipv4   = aws_vpc.this.cidr_block
  from_port   = tonumber(each.value)
  ip_protocol = "tcp"
  to_port     = tonumber(each.value)

  tags = merge(
    var.tags,
    {
      Name = "vpce-${var.name}-email-smtp-${each.value}"
    },
  )
}

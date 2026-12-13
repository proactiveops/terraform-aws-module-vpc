locals {
  # The position of an AZ in this list sets the CIDR blocks of its subnets, so the list is sorted.
  azs    = sort(length(var.azs) == 0 ? data.aws_availability_zones.available.names : var.azs)
  az_ids = { for az, subnet in aws_subnet.private : az => subnet.availability_zone_id }

  shared_principals = toset(length(var.org_units) > 0 ? [for ou in var.org_units : ou.arn] : [data.aws_organizations_organization.this.arn])

  # The VPC endpoint policies give access to the same principals that the module shares the subnets with.
  endpoint_principal_condition = length(var.org_units) > 0 ? {
    test     = "ForAnyValue:StringLike"
    variable = "aws:PrincipalOrgPaths"
    values   = sort([for ou in var.org_units : "${trimsuffix(ou.path, "/")}/*"])
    } : {
    test     = "StringEquals"
    variable = "aws:PrincipalOrgID"
    values   = [data.aws_organizations_organization.this.id]
  }
}

resource "aws_vpc" "this" {
  cidr_block = var.ipv4_cidr_block

  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = merge(
    var.tags,
    {
      Name = var.name
    },
  )
}

resource "aws_default_security_group" "this" {
  vpc_id = aws_vpc.this.id

  tags = merge(
    var.tags,
    {
      Name = "${var.name}-default-DO-NOT-USE"
    },
  )
}

resource "aws_flow_log" "this" {
  log_destination_type = "s3"
  log_destination = provider::aws::arn_build(
    data.aws_partition.current.partition,
    "s3",
    "",
    "",
    "${var.logging_bucket_flows}/vpc"
  )

  traffic_type = "ALL"
  vpc_id       = aws_vpc.this.id

  tags = merge(
    var.tags,
    {
      Name = var.name
    },
  )
}

resource "aws_ram_resource_share" "vpc" {
  name = "vpc-${var.name}"

  allow_external_principals = false

  tags = merge(
    var.tags,
    {
      Name = "vpc-${var.name}"
    },
  )
}

resource "aws_ram_principal_association" "vpc" {
  for_each = local.shared_principals

  principal          = each.value
  resource_share_arn = aws_ram_resource_share.vpc.arn
}

resource "aws_ram_resource_association" "subnet_private" {
  for_each = aws_subnet.private

  resource_arn       = each.value.arn
  resource_share_arn = aws_ram_resource_share.vpc.arn
}

resource "aws_ram_resource_association" "subnet_public" {
  for_each = { for az, subnet in aws_subnet.public : az => subnet if var.share_public_subnets }

  resource_arn       = each.value.arn
  resource_share_arn = aws_ram_resource_share.vpc.arn
}

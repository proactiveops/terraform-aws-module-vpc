locals {
  private_subnet_base   = cidrsubnet(var.ipv4_cidr_block, 1, 0)
  private_subnets_cidrs = { for az in local.azs : az => cidrsubnet(local.private_subnet_base, 3, index(local.azs, az)) }
  natgw_azs             = var.natgw_per_subnet ? toset(local.azs) : toset([local.azs[0]])
  natgw_lookup          = { for az in local.azs : az => var.natgw_per_subnet ? az : local.azs[0] }

  gateway_endpoint_route_table_ids = concat(
    [aws_default_route_table.this.id],
    [for table in aws_route_table.private : table.id],
  )
}

# The default route table is private. A subnet that has no route table association uses this
# route table, so the subnet is not public by accident.
resource "aws_default_route_table" "this" {
  default_route_table_id = aws_vpc.this.default_route_table_id

  tags = merge(
    var.tags,
    {
      Name    = "${var.name}-private-default"
      Network = "Private"
    },
  )
}

resource "aws_route" "default_nat_gateway" {
  route_table_id         = aws_default_route_table.this.id
  destination_cidr_block = "0.0.0.0/0"
  nat_gateway_id         = aws_nat_gateway.this[local.azs[0]].id
}

# Before version 2 the default route table was the public route table. This move changes the
# target of the existing default route in place, from the internet gateway to the NAT gateway.
moved {
  from = aws_route.public_internet_gateway
  to   = aws_route.default_nat_gateway
}

resource "aws_subnet" "private" {
  for_each = toset(local.azs)

  vpc_id     = aws_vpc.this.id
  cidr_block = local.private_subnets_cidrs[each.value]

  availability_zone       = each.value
  map_public_ip_on_launch = false

  tags = merge(
    var.tags,
    {
      Name    = "${var.name}-private-${each.value}"
      Network = "Private"
    },
  )
}

resource "aws_route_table" "private" {
  for_each = aws_subnet.private

  vpc_id = aws_vpc.this.id

  tags = merge(
    var.tags,
    {
      Name    = "${var.name}-private-${each.key}"
      Network = "Private"
    },
  )
}

resource "aws_route" "private_nat_gateway" {
  for_each = aws_route_table.private

  route_table_id         = each.value.id
  destination_cidr_block = "0.0.0.0/0"
  nat_gateway_id         = aws_nat_gateway.this[local.natgw_lookup[each.key]].id
}

resource "aws_route_table_association" "private_subnets" {
  for_each = aws_subnet.private

  subnet_id      = each.value.id
  route_table_id = aws_route_table.private[each.key].id
}

resource "aws_eip" "nat_gateway" {
  for_each = local.natgw_azs

  domain = "vpc"

  # AWS cannot release the address of a NAT gateway after the internet gateway is gone.
  depends_on = [aws_internet_gateway.this]

  lifecycle {
    create_before_destroy = true
  }

  tags = merge(
    var.tags,
    {
      Name    = "${var.name}-natgw-${each.key}"
      Network = "Private"
    },
  )
}

resource "aws_nat_gateway" "this" {
  for_each = aws_eip.nat_gateway

  allocation_id = each.value.id
  subnet_id     = aws_subnet.public[each.key].id

  # A public NAT gateway needs the internet gateway of the VPC.
  depends_on = [aws_internet_gateway.this]

  tags = merge(
    var.tags,
    {
      Name    = "${var.name}-${each.key}"
      Network = "Private"
    },
  )
}

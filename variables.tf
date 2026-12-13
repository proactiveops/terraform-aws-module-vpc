variable "azs" {
  description = "Availability Zones (AZs) to use. If the set is empty, the module uses all available AZs in the region. The module puts the AZs in alphabetical order to calculate the CIDR blocks of the subnets."
  type        = set(string)

  default = []
}

variable "endpoints" {
  description = "Interface VPC endpoints to create. Each key is an AWS service name, for example ecr.dkr or ssm. The module always creates the S3 and DynamoDB gateway endpoints, so it ignores the s3 and dynamodb keys. If ecr.dkr or ssm is true, the S3 gateway endpoint policy also gives access to the AWS buckets of that service."
  type        = map(bool)

  default = {}
}

variable "interface_endpoint_azs" {
  description = "Availability Zones (AZs) in which the module creates the network interfaces of the interface VPC endpoints. Each value must be an AZ that the VPC uses. If the set is empty, the module uses all AZs of the VPC. The module ignores an AZ for a service that is not available in that AZ. Each endpoint has an hourly charge for each AZ. Resources in the other AZs can still use the endpoints."
  type        = set(string)

  default = []
}

variable "ipv4_cidr_block" {
  description = "CIDR block for the VPC."
  type        = string

  default = "10.128.0.0/16"

  validation {
    error_message = "CIDR block must be a valid IPv4 CIDR."
    condition     = can(cidrsubnet(var.ipv4_cidr_block, 0, 0))
  }

  validation {
    # Each subnet is four bits smaller than the VPC, and AWS does not accept a subnet smaller than /28.
    error_message = "CIDR block must have a prefix length from /16 to /24."
    condition     = try(tonumber(split("/", var.ipv4_cidr_block)[1]) >= 16 && tonumber(split("/", var.ipv4_cidr_block)[1]) <= 24, false)
  }
}

variable "logging_bucket_dns" {
  description = "Name of the S3 bucket for Route 53 DNS query logs."
  type        = string
}

variable "logging_bucket_flows" {
  description = "Name of the S3 bucket for VPC flow logs."
  type        = string
}

variable "name" {
  description = "The name of the VPC."
  type        = string
}

variable "natgw_per_subnet" {
  description = "If true, the module creates one NAT gateway in each AZ. If false, the module creates one NAT gateway in the first AZ, and all private subnets use it."
  type        = bool

  default = true
}

variable "org_units" {
  description = "Organizational units (OUs) to share the subnets with. Each value contains the ARN and the path of an OU. The path has the format o-a1b2c3d4e5/r-ab12/ou-ab12-11111111/. The VPC endpoint policies give access only to principals in these OUs and in the OUs below them. If the map is empty, the module shares the subnets with the full organization."
  type = map(
    object({
      arn  = string
      path = string
    })
  )
  default = {}

  validation {
    error_message = "Each path must have the format o-a1b2c3d4e5/r-ab12/ou-ab12-11111111/."
    condition     = alltrue([for ou in var.org_units : can(regex("^o-[a-z0-9]{10,32}/r-[a-z0-9]{4,32}(/ou-[a-z0-9]{4,32}-[a-z0-9]{8,32})+/?$", ou.path))])
  }
}

variable "share_public_subnets" {
  description = "If true, the module also shares the public subnets. If false, the module shares only the private subnets."
  type        = bool

  default = false
}

variable "tags" {
  description = "Tags to apply to all resources that support tags. The map must contain the Environment key."
  type        = map(string)

  default = {}

  validation {
    error_message = "Must contain at least one tag."
    condition     = length(keys(var.tags)) > 0
  }

  validation {
    error_message = "Environment tag must be set."
    condition     = contains(keys(var.tags), "Environment")
  }
}

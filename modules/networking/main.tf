# PRIVATE SUBNETS AND NETWORKING
# ------------------------------------------------------------------------------

# Create 3 private subnets
resource "aws_subnet" "private" {
  count             = 3
  vpc_id            = var.vpc_id
  cidr_block        = ["172.31.48.0/20", "172.31.64.0/20", "172.31.80.0/20"][count.index]
  availability_zone = ["ap-south-1a", "ap-south-1b", "ap-south-1c"][count.index]

  tags = {
    Name        = "${var.environment}-${var.project}-private-subnet-${count.index + 1}"
    Environment = var.environment
    Project     = var.project
    Type        = "Private"
  }
}

# Our fixed outbound IP, 43.205.19.225. Partners may allowlist it: never release it.
# The NAT instance (nat_instance.tf) attaches it at boot. Named for the old gateway.
resource "aws_eip" "nat_gateway_eip" {
  domain = "vpc"

  lifecycle {
    prevent_destroy = true
  }

  tags = {
    Name        = "${var.environment}-${var.project}-nat-eip"
    Environment = var.environment
    Project     = var.project
  }
}

# Private route table
resource "aws_route_table" "private" {
  vpc_id = var.vpc_id

  route {
    cidr_block           = "0.0.0.0/0"
    network_interface_id = aws_network_interface.nat_instance.id
  }

  tags = {
    Name        = "${var.environment}-${var.project}-private-rt"
    Environment = var.environment
    Project     = var.project
  }
}

# Associate private subnets with private route table
resource "aws_route_table_association" "private" {
  count          = length(aws_subnet.private)
  subnet_id      = aws_subnet.private[count.index].id
  route_table_id = aws_route_table.private.id
} 
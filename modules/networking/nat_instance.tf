# NAT instance: all outbound traffic since 2026-12-17. Replaced the NAT gateway,
# deleted 2026-12-18, about $37 a month cheaper. At boot it takes the fixed
# outbound IP (aws_eip.nat_gateway_eip in main.tf).
# Plan: pfc-api docs/infra/AWS_COST_EXECUTION_PLAN.md, step 2.
#
# Private subnets route to the fixed network interface below. When the instance
# is replaced, the new one attaches the same interface, so routes never change.

locals {
  nat_name = "${var.environment}-${var.project}-nat-instance"
}

# Looked up by zone: an index into public_subnets_id could change order and
# replace the network interface.
data "aws_subnet" "nat" {
  vpc_id            = var.vpc_id
  availability_zone = "ap-south-1c"

  filter {
    name   = "map-public-ip-on-launch"
    values = ["true"]
  }
}

resource "aws_security_group" "nat_instance" {
  name        = "${local.nat_name}-sg"
  description = "NAT instance: inbound from the private subnets only"
  vpc_id      = var.vpc_id

  ingress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = aws_subnet.private[*].cidr_block
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_network_interface" "nat_instance" {
  description       = "${local.nat_name} fixed interface, target of the private route"
  subnet_id         = data.aws_subnet.nat.id
  security_groups   = [aws_security_group.nat_instance.id]
  source_dest_check = false

  tags = {
    Name = local.nat_name
  }

  lifecycle {
    ignore_changes  = [attachment]
    prevent_destroy = true
  }
}

resource "aws_iam_role" "nat_instance" {
  name = "${local.nat_name}-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "ec2.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy" "nat_instance" {
  name = "network-interface"
  role = aws_iam_role.nat_instance.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect    = "Allow"
        Action    = ["ec2:AttachNetworkInterface", "ec2:ModifyNetworkInterfaceAttribute", "ec2:AssociateAddress"]
        Resource  = "*"
        Condition = { StringEquals = { "ec2:ResourceTag/Name" = local.nat_name } }
      },
      {
        Effect   = "Allow"
        Action   = "ec2:AssociateAddress"
        Resource = "arn:aws:ec2:*:*:elastic-ip/${aws_eip.nat_gateway_eip.id}"
      },
    ]
  })
}

resource "aws_iam_instance_profile" "nat_instance" {
  name = "${local.nat_name}-profile"
  role = aws_iam_role.nat_instance.name
}

resource "aws_launch_template" "nat_instance" {
  name          = local.nat_name
  image_id      = "ami-05ff6de43853ed45a" # fck-nat-al2023-hvm-1.4.0-20261109-arm64-ebs
  instance_type = "t4g.nano"
  user_data = base64encode(<<-EOT
    #!/bin/bash
    echo eni_id=${aws_network_interface.nat_instance.id} >> /etc/fck-nat.conf
    echo eip_id=${aws_eip.nat_gateway_eip.id} >> /etc/fck-nat.conf
    systemctl restart fck-nat
  EOT
  )
  vpc_security_group_ids = [aws_security_group.nat_instance.id]

  iam_instance_profile {
    arn = aws_iam_instance_profile.nat_instance.arn
  }

  metadata_options {
    http_tokens = "required"
  }

  # The role only works on resources with this Name tag.
  dynamic "tag_specifications" {
    for_each = ["instance", "network-interface"]
    content {
      resource_type = tag_specifications.value
      tags = {
        Name        = local.nat_name
        Environment = var.environment
        Project     = var.project
      }
    }
  }
}

resource "aws_autoscaling_group" "nat_instance" {
  name                      = local.nat_name
  min_size                  = 1
  max_size                  = 1
  desired_capacity          = 1
  vpc_zone_identifier       = [data.aws_subnet.nat.id]
  health_check_type         = "EC2"
  health_check_grace_period = 60
  enabled_metrics           = ["GroupInServiceInstances"]

  launch_template {
    id      = aws_launch_template.nat_instance.id
    version = aws_launch_template.nat_instance.latest_version
  }

  # The boot script needs these permissions on its first try.
  depends_on = [aws_iam_role_policy.nat_instance]
}

resource "aws_sns_topic" "nat_instance" {
  name = "${local.nat_name}-down"
}

resource "aws_cloudwatch_metric_alarm" "nat_instance" {
  alarm_name          = "${local.nat_name}-down"
  alarm_description   = "No NAT instance in service: the app has no outbound internet."
  namespace           = "AWS/AutoScaling"
  metric_name         = "GroupInServiceInstances"
  dimensions          = { AutoScalingGroupName = aws_autoscaling_group.nat_instance.name }
  statistic           = "Minimum"
  period              = 60
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = [aws_sns_topic.nat_instance.arn]
  ok_actions          = [aws_sns_topic.nat_instance.arn]
}

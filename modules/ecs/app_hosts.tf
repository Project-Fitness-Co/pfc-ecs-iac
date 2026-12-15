# New app hosts: AMD t3a.medium, same 2 vCPU / 4 GB as t3.medium at about 55%
# of the price in Mumbai. They run beside the old hosts (main.tf) until the
# service is moved over. Plan: pfc-api docs/infra/AWS_COST_EXECUTION_PLAN.md.

locals {
  app_hosts = "${var.environment}-${var.project}-app"
}

# Tasks have their own network interfaces (awsvpc), so nothing needs to reach
# the host itself. Shell access is through SSM Session Manager.
resource "aws_security_group" "app_hosts" {
  name        = "${local.app_hosts}-hosts-sg"
  description = "App hosts: outbound only"
  vpc_id      = var.vpc_id

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_iam_role_policy_attachment" "ec2_instance_role_ssm" {
  role       = aws_iam_role.ec2_instance_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_launch_template" "app_hosts" {
  name          = "${local.app_hosts}-host"
  image_id      = "ami-037f5939f42614ef6" # al2023-ami-ecs-hvm-2023.0.20261207-kernel-6.1-x86_64
  instance_type = "t3a.medium"
  user_data = base64encode(<<-EOT
    #!/bin/bash
    echo ECS_CLUSTER=${aws_ecs_cluster.pfc-cluster.name} >> /etc/ecs/ecs.config
  EOT
  )
  vpc_security_group_ids = [aws_security_group.app_hosts.id]

  iam_instance_profile {
    arn = aws_iam_instance_profile.ec2_instance_role_profile.arn
  }

  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }

  monitoring {
    enabled = false
  }
}

resource "aws_autoscaling_group" "app_hosts" {
  name                  = "${local.app_hosts}-asg"
  min_size              = 2
  max_size              = 3
  desired_capacity      = 2
  vpc_zone_identifier   = var.public_subnets_id
  health_check_type     = "EC2"
  protect_from_scale_in = true

  launch_template {
    id      = aws_launch_template.app_hosts.id
    version = "$Latest"
  }

  # ECS adds the third host during a deploy and removes it afterwards.
  lifecycle {
    ignore_changes = [desired_capacity]
  }

  dynamic "tag" {
    for_each = {
      Name             = "${local.app_hosts}-host"
      Environment      = var.environment
      Project          = var.project
      AmazonECSManaged = "true" # ECS managed scaling needs this tag
    }
    content {
      key                 = tag.key
      value               = tag.value
      propagate_at_launch = true
    }
  }
}

resource "aws_ecs_capacity_provider" "app_hosts" {
  name = "${local.app_hosts}-cp"

  auto_scaling_group_provider {
    auto_scaling_group_arn = aws_autoscaling_group.app_hosts.arn
    managed_draining       = "ENABLED"
    # Never remove a host that is running a task.
    managed_termination_protection = "ENABLED"

    managed_scaling {
      status                    = "ENABLED"
      target_capacity           = 100
      minimum_scaling_step_size = 1
      maximum_scaling_step_size = 1
    }
  }
}

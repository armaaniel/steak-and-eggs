terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  backend "s3" {
    bucket       = "steakneggs-tfstate"
    key          = "steakneggs/terraform.tfstate"
    region       = "us-west-1"
    encrypt      = true
    use_lockfile = true
  }
}

provider "aws" {
  region = "us-west-1"
}

resource "aws_vpc" "steakneggs" {
  cidr_block = "10.0.0.0/16"
	enable_dns_hostnames = true
	
	tags = {
		Name = "steakneggs_vpc"
	}
}

resource "aws_subnet" "alb_ecs_public" {
	vpc_id = aws_vpc.steakneggs.id
	cidr_block = "10.0.0.0/24"
	availability_zone = "us-west-1a"
  map_public_ip_on_launch = true
	
	tags = {
		Name = "alb_ecs_public"
	}
}

resource "aws_subnet" "alb_ecs_public_b" {
	vpc_id = aws_vpc.steakneggs.id
	cidr_block = "10.0.1.0/24"
	availability_zone = "us-west-1c"
  map_public_ip_on_launch = true
	
	tags = { 
		Name = "alb_ecs_public_b" 
	}
}	

resource "aws_subnet" "pg_redis_private" {
	vpc_id = aws_vpc.steakneggs.id
	cidr_block = "10.0.2.0/24"
	availability_zone = "us-west-1a"
	
	tags = {
		Name = "pg_redis_private"
	}
}

resource "aws_subnet" "pg_redis_private_unused" {
	vpc_id = aws_vpc.steakneggs.id
	cidr_block = "10.0.3.0/24"
	availability_zone = "us-west-1c"
	
	tags = {
		Name = "pg_redis_private_unused"
	}
}

resource "aws_internet_gateway" "main" {
	vpc_id = aws_vpc.steakneggs.id
}

resource "aws_route_table" "out" {
	vpc_id = aws_vpc.steakneggs.id
	
	route {
		cidr_block = "0.0.0.0/0"
		gateway_id = aws_internet_gateway.main.id
	}
}

resource "aws_route_table_association" "out_a" {
	subnet_id = aws_subnet.alb_ecs_public.id
	route_table_id = aws_route_table.out.id
}

resource "aws_route_table_association" "out_b" {
	subnet_id = aws_subnet.alb_ecs_public_b.id
	route_table_id = aws_route_table.out.id
}

resource "aws_security_group" "alb" {
	name = "steakneggs-alb-sg"
	vpc_id = aws_vpc.steakneggs.id
	
	ingress {
		from_port = 80
		to_port = 80
		protocol = "tcp"
		cidr_blocks = ["0.0.0.0/0"]
	}
	
	ingress {
		from_port = 443
		to_port = 443
		protocol = "tcp"
		cidr_blocks = ["0.0.0.0/0"]
	}
	
	egress {
		from_port = 0
		to_port = 0
		protocol = "-1"
		cidr_blocks = ["0.0.0.0/0"]
	}
}

resource "aws_security_group" "ecs" {
	name = "steakneggs-ecs-sg"
	vpc_id = aws_vpc.steakneggs.id
	
	ingress {
		from_port = 3000
		to_port = 3000
		protocol = "tcp"
		security_groups = [aws_security_group.alb.id]
	}
	
	ingress {
		from_port = 3001
		to_port = 3001
		protocol = "tcp"
		security_groups = [aws_security_group.alb.id]
	}
	
	egress {
		from_port = 0
		to_port = 0
		protocol = "-1"
		cidr_blocks = ["0.0.0.0/0"]
	}
}

resource "aws_security_group" "db" {
	name = "steakneggs-db-sg"
	vpc_id = aws_vpc.steakneggs.id
	
	ingress {
		from_port = 5432
		to_port = 5432
		protocol = "tcp"
		security_groups = [aws_security_group.ecs.id]
	}
}

resource "aws_security_group" "redis" {
	name = "steakneggs-redis-sg"
	vpc_id = aws_vpc.steakneggs.id
	
	ingress {
		from_port = 6379
		to_port = 6379
		protocol = "tcp"
		security_groups = [aws_security_group.ecs.id]		
	}
}

resource "aws_db_subnet_group" "main" {
	name = "steakneggs-db-subnets"
	subnet_ids = [aws_subnet.pg_redis_private.id, aws_subnet.pg_redis_private_unused.id]
}

resource "aws_db_instance" "postgres" {
	identifier = "steakneggs-db"
	engine = "postgres"
	engine_version = "17"
	instance_class = "db.t4g.micro"
	allocated_storage = 20
	storage_type = "gp3"
	
	db_name = "steakneggs"
	username = "steakneggs"
	password_wo = ephemeral.aws_ssm_parameter.db_password.value
	password_wo_version = 1
	
	db_subnet_group_name = aws_db_subnet_group.main.name
	vpc_security_group_ids = [aws_security_group.db.id]
	
	backup_retention_period = 7
	backup_window = "03:00-04:00"
	
	maintenance_window = "Mon:04:00-Mon:05:00"
	storage_encrypted = true
	
	skip_final_snapshot = false
	final_snapshot_identifier = "steakneggs-db-final"
	deletion_protection = true
	
	performance_insights_enabled = true
	
	tags = {
		Name = "steakneggs-db"
	}
}

data "aws_caller_identity" "current" {}

locals {
  parameter_arn = "arn:aws:ssm:us-west-1:${data.aws_caller_identity.current.account_id}:parameter/steakneggs"
}

ephemeral "aws_ssm_parameter" "db_password" {
  arn             = "${local.parameter_arn}/db_password"
  with_decryption = true
}

resource "aws_ssm_parameter" "database_url" {
  name             = "/steakneggs/database_url"
  type             = "SecureString"
  value_wo         = "postgresql://steakneggs:${ephemeral.aws_ssm_parameter.db_password.value}@${aws_db_instance.postgres.endpoint}/steakneggs"
  value_wo_version = 1
}

resource "aws_elasticache_subnet_group" "main" {
	name = "steakneggs-redis-subnets"
	subnet_ids = [aws_subnet.pg_redis_private.id, aws_subnet.pg_redis_private_unused.id]
}

resource "aws_elasticache_replication_group" "redis" {
  replication_group_id = "steakneggs-redis"
  description          = "steakneggs redis"
  engine               = "valkey"
  engine_version       = "8.2"
  node_type            = "cache.t4g.micro"
  num_cache_clusters   = 1
  port                 = 6379

  subnet_group_name    = aws_elasticache_subnet_group.main.name
  security_group_ids   = [aws_security_group.redis.id]

  transit_encryption_enabled = true

  maintenance_window   = "sat:04:00-sat:05:00"

  tags = {
    Name = "steakneggs-redis"
  }
}

resource "aws_lb" "main" {
	name = "steakneggs-alb"
	security_groups = [aws_security_group.alb.id]
	subnets = [aws_subnet.alb_ecs_public.id, aws_subnet.alb_ecs_public_b.id]
	
	tags = {
		Name = "steakneggs-alb"
	}
}

resource "aws_lb_target_group" "ecs" {
	name = "steakneggs-tg"
	port = 3000
	protocol = "HTTP"
	vpc_id = aws_vpc.steakneggs.id
	
	target_type = "ip"
	deregistration_delay = 30
	load_balancing_algorithm_type = "least_outstanding_requests"
	
	health_check {
		healthy_threshold = 2
		interval = 5
		matcher = "200"
		path = "/"
		port = "3001"
		timeout = 3
		unhealthy_threshold = 3
	}
	
	tags = {
		Name = "steakneggs-tg"
	}
}

data "aws_acm_certificate" "main" {
  domain   = "www.steakneggs.art"
  statuses = ["ISSUED"]
}

resource "aws_lb_listener" "https" {
	load_balancer_arn = aws_lb.main.arn
	port = "443"
	protocol = "HTTPS"
	ssl_policy = "ELBSecurityPolicy-TLS13-1-2-2021-06"
	certificate_arn = data.aws_acm_certificate.main.arn
	
	default_action {
		type = "forward"
		target_group_arn = aws_lb_target_group.ecs.arn
	}
}

resource "aws_lb_listener" "http" {
	load_balancer_arn = aws_lb.main.arn
	port = "80"
	protocol = "HTTP"
	
	default_action {
		type = "redirect"
		
		redirect {
			port = "443"
			protocol = "HTTPS"
			status_code = "HTTP_301"
		}
	}
}

resource "aws_iam_role" "ecs_execution_role" {
  name = "steakneggs"
  
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "ecs-tasks.amazonaws.com"
        }
      }
    ]
  })
}

resource "aws_iam_role" "ecs_task_role" {
  name = "steakneggs-task-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "ecs-tasks.amazonaws.com"
        }
      }
    ]
  })
}

resource "aws_iam_role" "scheduler_role" {
	name = "steakneggs-scheduler-role"
	assume_role_policy = jsonencode({
		Version = "2012-10-17"
		Statement = [{
			Action = "sts:AssumeRole"
			Effect = "Allow"
			Principal = { Service = "scheduler.amazonaws.com" }
		}]
	})
}

resource "aws_iam_role_policy" "ecs_exec" {
  name = "ecs-exec"
  role = aws_iam_role.ecs_task_role.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "ssmmessages:CreateControlChannel",
          "ssmmessages:CreateDataChannel",
          "ssmmessages:OpenControlChannel",
          "ssmmessages:OpenDataChannel"
        ]
        Resource = "*"
      }
    ]
  })
}

resource "aws_iam_role_policy" "cloudwatch_read" {
  name = "cloudwatch-read"
  role = aws_iam_role.ecs_task_role.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "cloudwatch:GetMetricData"
        ]
        Resource = "*"
      }
    ]
  })
}

resource "aws_s3_bucket" "archive" {
  bucket = "steakneggs-datacat-archive"
}

resource "aws_s3_bucket_public_access_block" "archive" {
  bucket                  = aws_s3_bucket.archive.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_iam_role_policy" "archive_write" {
  name = "archive-write"
  role = aws_iam_role.ecs_task_role.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["s3:PutObject", "s3:GetObject"]
        Resource = "${aws_s3_bucket.archive.arn}/*"
      },
      {
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = aws_s3_bucket.archive.arn
      }
    ]
  })
}

resource "aws_iam_role_policy" "scheduler_ecs" {
  role = aws_iam_role.scheduler_role.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["ecs:RunTask", "iam:PassRole"]
      Resource = "*"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "ecs_execution_role_policy" {
  role       = aws_iam_role.ecs_execution_role.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

resource "aws_iam_role_policy" "read_secrets" {
  name = "read-secrets"
  role = aws_iam_role.ecs_execution_role.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["ssm:GetParameters"]
        Resource = "${local.parameter_arn}/*"
      }
    ]
  })
}

resource "aws_ecs_cluster" "main" {
	name = "steakneggs"
}

resource "aws_ecr_repository" "steakneggs" {
  name = "steakneggs"

  image_tag_mutability = "MUTABLE"

  image_scanning_configuration {
    scan_on_push = true
  }
}

resource "aws_ecr_repository" "ingester" {
  name = "ingester"

  image_tag_mutability = "MUTABLE"

  image_scanning_configuration {
    scan_on_push = true
  }
}

resource "aws_ecr_lifecycle_policy" "steakneggs" {
  repository = aws_ecr_repository.steakneggs.name

  policy = jsonencode({
    rules = [
      {
        rulePriority = 1
        description  = "Keep last 3 images"
        selection = {
          tagStatus = "any"
          countType = "imageCountMoreThan"
          countNumber = 3
        }
        action = {
          type = "expire"
        }
      }
    ]
  })
}

resource "aws_ecr_lifecycle_policy" "ingester" {
  repository = aws_ecr_repository.ingester.name

  policy = jsonencode({
    rules = [
      {
        rulePriority = 1
        description  = "Keep last 3 images"
        selection = {
          tagStatus = "any"
          countType = "imageCountMoreThan"
          countNumber = 3
        }
        action = {
          type = "expire"
        }
      }
    ]
  })
}

resource "aws_cloudwatch_log_group" "steakneggs" {
  name              = "/ecs/steakneggs"
  retention_in_days = 3
}

resource "aws_cloudwatch_log_group" "ingester" {
  name              = "/ecs/ingester"
  retention_in_days = 3
}

resource "aws_ecs_task_definition" "steakneggs" {
  family                   = "steakneggs"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = "256"
  memory                   = "512"
  execution_role_arn       = aws_iam_role.ecs_execution_role.arn
	task_role_arn      			 = aws_iam_role.ecs_task_role.arn
	
	runtime_platform {
	    operating_system_family = "LINUX"
	    cpu_architecture        = "ARM64"
	  }

  container_definitions = jsonencode([
    {
      name      = "steakneggs"
      image     = "${aws_ecr_repository.steakneggs.repository_url}:latest"
      essential = true
      portMappings = [
        {
          containerPort = 3000
          protocol      = "tcp"
        },
        {
          containerPort = 3001
          protocol      = "tcp"
        }
      ]

      environment = [
        { name = "RAILS_ENV", value = "production" },
        { name = "RAILS_LOG_TO_STDOUT", value = "true" },
        {
          name  = "REDIS_URL",
					value = "rediss://${aws_elasticache_replication_group.redis.primary_endpoint_address}:6379/0"
				},					
        { name = "RDS_INSTANCE_ID", value = aws_db_instance.postgres.identifier },
        { name = "REDIS_NODE_ID", value = tolist(aws_elasticache_replication_group.redis.member_clusters)[0] },
        { name = "ALB_METRIC_ID", value = aws_lb.main.arn_suffix },
        { name = "TARGET_GROUP_METRIC_ID", value = aws_lb_target_group.ecs.arn_suffix }
      ]

      secrets = [
        { name = "DATABASE_URL", valueFrom = aws_ssm_parameter.database_url.arn },
        { name = "SYNTHETIC_KEY", valueFrom = "${local.parameter_arn}/synthetic_key" },
        { name = "GITHUB_WEBHOOK_SECRET", valueFrom = "${local.parameter_arn}/github_webhook_secret" },
        { name = "API_KEY", valueFrom = "${local.parameter_arn}/api_key" },
        { name = "SENTRY_DSN", valueFrom = "${local.parameter_arn}/sentry_dsn" },
        { name = "SECRET_KEY_BASE", valueFrom = "${local.parameter_arn}/secret_key_base" }
      ]

      logConfiguration = {
        logDriver = "awslogs"
        options = {
          "awslogs-group"         = aws_cloudwatch_log_group.steakneggs.name
          "awslogs-region"        = "us-west-1"
          "awslogs-stream-prefix" = "ecs"
        }
      }
    }
  ])

  tags = {
    Name = "steakneggs-task-definition"
  }
}

resource "aws_ecs_task_definition" "ingester" {
  family                   = "ingester"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = "512"
  memory                   = "1024"
  execution_role_arn       = aws_iam_role.ecs_execution_role.arn
	task_role_arn      			 = aws_iam_role.ecs_task_role.arn
	
	runtime_platform {
	    operating_system_family = "LINUX"
	    cpu_architecture        = "ARM64"
	  }

  container_definitions = jsonencode([
    {
      name      = "ingester"
      image     = "${aws_ecr_repository.ingester.repository_url}:latest"
      essential = true
      

      environment = [
        {
          name  = "REDIS_URL",
					value = "rediss://${aws_elasticache_replication_group.redis.primary_endpoint_address}:6379/0"
				},					
        { name = "RUBY_YJIT_ENABLE", value = "1" },
      ]

      secrets = [
        { name = "DATABASE_URL", valueFrom = aws_ssm_parameter.database_url.arn },
        { name = "API_KEY", valueFrom = "${local.parameter_arn}/api_key" },
        { name = "SENTRY_DSN", valueFrom = "${local.parameter_arn}/sentry_dsn" }
      ]

      logConfiguration = {
        logDriver = "awslogs"
        options = {
          "awslogs-group"         = aws_cloudwatch_log_group.ingester.name
          "awslogs-region"        = "us-west-1"
          "awslogs-stream-prefix" = "ecs"
        }
      }
    }
  ])

  tags = {
    Name = "ingester-task-definition"
  }
}

resource "aws_ecs_service" "steakneggs" {
  name            = "steakneggs"
  cluster         = aws_ecs_cluster.main.id
  task_definition = aws_ecs_task_definition.steakneggs.arn
  desired_count   = 1
  launch_type     = "FARGATE"
  enable_execute_command = true
  health_check_grace_period_seconds = 120

  network_configuration {
    subnets          = [aws_subnet.alb_ecs_public.id, aws_subnet.alb_ecs_public_b.id]
    security_groups  = [aws_security_group.ecs.id]
    assign_public_ip = true
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.ecs.arn
    container_name   = "steakneggs"
    container_port   = 3000
  }

  depends_on = [aws_lb_listener.https]

  lifecycle {
    ignore_changes = [desired_count]
  }
}

resource "aws_appautoscaling_target" "steakneggs" {
  service_namespace  = "ecs"
  resource_id        = "service/${aws_ecs_cluster.main.name}/${aws_ecs_service.steakneggs.name}"
  scalable_dimension = "ecs:service:DesiredCount"
  min_capacity       = 1
  max_capacity       = 12
}

resource "aws_appautoscaling_policy" "steakneggs_cpu" {
  name               = "steakneggs-cpu"
  policy_type        = "TargetTrackingScaling"
  service_namespace  = aws_appautoscaling_target.steakneggs.service_namespace
  resource_id        = aws_appautoscaling_target.steakneggs.resource_id
  scalable_dimension = aws_appautoscaling_target.steakneggs.scalable_dimension

  target_tracking_scaling_policy_configuration {
    target_value       = 50
    scale_out_cooldown = 60
    scale_in_cooldown  = 300

    customized_metric_specification {
      metric_name = "CPUUtilization"
      namespace   = "AWS/ECS"
      statistic   = "Maximum"

      dimensions {
        name  = "ClusterName"
        value = aws_ecs_cluster.main.name
      }

      dimensions {
        name  = "ServiceName"
        value = aws_ecs_service.steakneggs.name
      }
    }
  }
}

resource "aws_appautoscaling_policy" "steakneggs_cpu_burst" {
  name               = "steakneggs-cpu-burst"
  policy_type        = "StepScaling"
  service_namespace  = aws_appautoscaling_target.steakneggs.service_namespace
  resource_id        = aws_appautoscaling_target.steakneggs.resource_id
  scalable_dimension = aws_appautoscaling_target.steakneggs.scalable_dimension

  step_scaling_policy_configuration {
    adjustment_type          = "PercentChangeInCapacity"
    min_adjustment_magnitude = 1
    cooldown                 = 0
    metric_aggregation_type  = "Maximum"

    step_adjustment {
      metric_interval_lower_bound = 0
      scaling_adjustment          = 100
    }
  }
}

resource "aws_cloudwatch_metric_alarm" "steakneggs_cpu_burst" {
  alarm_name          = "steakneggs-cpu-burst"
  namespace           = "Steakneggs"
  metric_name         = "CpuPercent"
  statistic           = "Maximum"
  period              = 10
  evaluation_periods  = 1
  threshold           = 60
  comparison_operator = "GreaterThanThreshold"
  alarm_actions       = [aws_appautoscaling_policy.steakneggs_cpu_burst.arn]

  dimensions = {
    ServiceName = aws_ecs_service.steakneggs.name
  }
}

resource "aws_ecs_service" "ingester" {
  name            = "ingester"
  cluster         = aws_ecs_cluster.main.id
  task_definition = aws_ecs_task_definition.ingester.arn
  desired_count   = 1
  launch_type     = "FARGATE"
  enable_execute_command = true
	availability_zone_rebalancing = "DISABLED"
	deployment_minimum_healthy_percent = 0
	deployment_maximum_percent = 100

  network_configuration {
    subnets          = [aws_subnet.alb_ecs_public.id]
    security_groups  = [aws_security_group.ecs.id]
    assign_public_ip = true
  }

}

resource "aws_scheduler_schedule" "record" {
  name                = "record"
  schedule_expression = "cron(0 5 * * ? *)"

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = aws_ecs_cluster.main.arn
    role_arn = aws_iam_role.scheduler_role.arn

    ecs_parameters {
      task_definition_arn = aws_ecs_task_definition.steakneggs.arn
      launch_type         = "FARGATE"

      network_configuration {
        subnets          = [aws_subnet.alb_ecs_public.id, aws_subnet.alb_ecs_public_b.id]
        security_groups  = [aws_security_group.ecs.id]
        assign_public_ip = true
      }
    }

    input = jsonencode({
      containerOverrides = [{
        name    = "steakneggs"
        command = ["rake", "record"]
      }]
    })
  }
}

resource "aws_scheduler_schedule" "prune_traces" {
  name                = "prune_traces"
  schedule_expression = "cron(0 6 * * ? *)"

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = aws_ecs_cluster.main.arn
    role_arn = aws_iam_role.scheduler_role.arn

    ecs_parameters {
      task_definition_arn = aws_ecs_task_definition.steakneggs.arn
      launch_type         = "FARGATE"

      network_configuration {
        subnets          = [aws_subnet.alb_ecs_public.id, aws_subnet.alb_ecs_public_b.id]
        security_groups  = [aws_security_group.ecs.id]
        assign_public_ip = true
      }
    }

    input = jsonencode({
      containerOverrides = [{
        name    = "steakneggs"
        command = ["rake", "prune_traces"]
      }]
    })
  }
}

resource "aws_scheduler_schedule" "ticker_sync" {
  name                = "ticker_sync"
  schedule_expression = "cron(0 2 * * ? *)"

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = aws_ecs_cluster.main.arn
    role_arn = aws_iam_role.scheduler_role.arn

    ecs_parameters {
      task_definition_arn = aws_ecs_task_definition.steakneggs.arn
      launch_type         = "FARGATE"

      network_configuration {
        subnets          = [aws_subnet.alb_ecs_public.id, aws_subnet.alb_ecs_public_b.id]
        security_groups  = [aws_security_group.ecs.id]
        assign_public_ip = true
      }
    }

    input = jsonencode({
      containerOverrides = [{
        name    = "steakneggs"
        command = ["rake", "tickers:sync"]
      }]
    })
  }
}

output "alb_url" {
  value       = aws_lb.main.dns_name
  description = "Load balancer URL for DNS resolution"
}

output "db_endpoint" {
  value = aws_db_instance.postgres.endpoint
}

output "ecs_subnets" {
  value = [aws_subnet.alb_ecs_public.id, aws_subnet.alb_ecs_public_b.id]
}

output "ecs_security_group" {
  value = aws_security_group.ecs.id
}
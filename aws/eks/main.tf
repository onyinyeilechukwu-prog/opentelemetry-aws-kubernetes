terraform {
  required_version = ">= 1.11"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  backend "s3" {
    bucket       = "otel-demo-tfstate-376541704366"
    key          = "otel-demo/eks.tfstate"
    region       = "us-east-1"
    use_lockfile = true
  }
}

provider "aws" {
  region = "us-east-1"

  default_tags {
    tags = {
      Project = "otel-eks"
    }
  }
}

variable "admin_cidr" {
  type      = string
  sensitive = true
}

data "aws_route53_zone" "otel_domain" {
  name = "onyinyeilechukwu.com"
}

# Network
resource "aws_vpc" "eks_vpc" {
  cidr_block           = "10.1.0.0/16"
  enable_dns_hostnames = true

  tags = {
    Name = "otel-eks-vpc"
  }
}

resource "aws_subnet" "eks_public_a" {
  vpc_id            = aws_vpc.eks_vpc.id
  cidr_block        = "10.1.1.0/24"
  availability_zone = "us-east-1a"

  tags = {
    "kubernetes.io/role/elb" = "1"
  }
}

resource "aws_subnet" "eks_public_b" {
  vpc_id            = aws_vpc.eks_vpc.id
  cidr_block        = "10.1.3.0/24"
  availability_zone = "us-east-1b"

  tags = {
    "kubernetes.io/role/elb" = "1"
  }
}

resource "aws_subnet" "eks_private_a" {
  vpc_id            = aws_vpc.eks_vpc.id
  cidr_block        = "10.1.2.0/24"
  availability_zone = "us-east-1a"

  tags = {
    "kubernetes.io/role/internal-elb" = "1"
  }
}

resource "aws_subnet" "eks_private_b" {
  vpc_id            = aws_vpc.eks_vpc.id
  cidr_block        = "10.1.4.0/24"
  availability_zone = "us-east-1b"

  tags = {
    "kubernetes.io/role/internal-elb" = "1"
  }
}

resource "aws_default_security_group" "eks_default" {
  vpc_id = aws_vpc.eks_vpc.id
}

resource "aws_internet_gateway" "eks_igw" {
  vpc_id = aws_vpc.eks_vpc.id
}

resource "aws_eip" "eks_nat_eip" {
  domain = "vpc"
}

resource "aws_nat_gateway" "eks_nat" {
  allocation_id = aws_eip.eks_nat_eip.id
  subnet_id     = aws_subnet.eks_public_a.id

  depends_on = [aws_internet_gateway.eks_igw]
}

resource "aws_route_table" "eks_public_rt" {
  vpc_id = aws_vpc.eks_vpc.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.eks_igw.id
  }
}

resource "aws_route_table_association" "eks_public_a" {
  subnet_id      = aws_subnet.eks_public_a.id
  route_table_id = aws_route_table.eks_public_rt.id
}

resource "aws_route_table_association" "eks_public_b" {
  subnet_id      = aws_subnet.eks_public_b.id
  route_table_id = aws_route_table.eks_public_rt.id
}

resource "aws_route_table" "eks_private_rt" {
  vpc_id = aws_vpc.eks_vpc.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.eks_nat.id
  }
}

resource "aws_route_table_association" "eks_private_a" {
  subnet_id      = aws_subnet.eks_private_a.id
  route_table_id = aws_route_table.eks_private_rt.id
}

resource "aws_route_table_association" "eks_private_b" {
  subnet_id      = aws_subnet.eks_private_b.id
  route_table_id = aws_route_table.eks_private_rt.id
}

resource "aws_vpc_endpoint" "eks_s3" {
  vpc_id            = aws_vpc.eks_vpc.id
  service_name      = "com.amazonaws.us-east-1.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = [aws_route_table.eks_private_rt.id]
}

# IAM role for the cluster (the control plane)
resource "aws_iam_role" "eks_cluster" {
  name = "otel-eks-cluster-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect    = "Allow"
        Principal = { Service = "eks.amazonaws.com" }
        Action    = ["sts:AssumeRole", "sts:TagSession"]
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "eks_cluster_policy" {
  role       = aws_iam_role.eks_cluster.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy"
}

# IAM role for the worker nodes
resource "aws_iam_role" "eks_nodes" {
  name = "otel-eks-node-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect    = "Allow"
        Principal = { Service = "ec2.amazonaws.com" }
        Action    = "sts:AssumeRole"
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "eks_worker_node" {
  role       = aws_iam_role.eks_nodes.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy"
}

resource "aws_iam_role_policy_attachment" "eks_cni" {
  role       = aws_iam_role.eks_nodes.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy"
}

resource "aws_iam_role_policy_attachment" "eks_ecr_read" {
  role       = aws_iam_role.eks_nodes.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"
}

# The cluster
resource "aws_eks_cluster" "otel" {
  name     = "otel-eks"
  version  = "1.37"
  role_arn = aws_iam_role.eks_cluster.arn

  vpc_config {
    subnet_ids              = [aws_subnet.eks_private_a.id, aws_subnet.eks_private_b.id]
    endpoint_private_access = true
    endpoint_public_access  = true
    public_access_cidrs     = [var.admin_cidr]
  }

  access_config {
    authentication_mode                         = "API"
    bootstrap_cluster_creator_admin_permissions = false
  }

  upgrade_policy {
    support_type = "STANDARD"
  }

  depends_on = [aws_iam_role_policy_attachment.eks_cluster_policy]
}

# Who may use kubectl: onyinye-01, as cluster admin
resource "aws_eks_access_entry" "admin" {
  cluster_name  = aws_eks_cluster.otel.name
  principal_arn = "arn:aws:iam::376541704366:user/onyinye-01"
}

resource "aws_eks_access_policy_association" "admin" {
  cluster_name  = aws_eks_cluster.otel.name
  principal_arn = aws_eks_access_entry.admin.principal_arn
  policy_arn    = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"

  access_scope {
    type = "cluster"
  }
}

# The worker nodes
resource "aws_eks_node_group" "otel" {
  cluster_name    = aws_eks_cluster.otel.name
  node_group_name = "otel-nodes"
  node_role_arn   = aws_iam_role.eks_nodes.arn
  subnet_ids      = [aws_subnet.eks_private_a.id, aws_subnet.eks_private_b.id]
  instance_types  = ["m7i-flex.large"]
  ami_type        = "AL2023_x86_64_STANDARD"
  disk_size       = 30

  scaling_config {
    desired_size = 2
    min_size     = 2
    max_size     = 2
  }

  update_config {
    max_unavailable = 1
  }

  depends_on = [
    aws_iam_role_policy_attachment.eks_worker_node,
    aws_iam_role_policy_attachment.eks_cni,
    aws_iam_role_policy_attachment.eks_ecr_read
  ]
}

# HTTPS certificate
resource "aws_acm_certificate" "eks_cert" {
  domain_name               = "onyinyeilechukwu.com"
  subject_alternative_names = ["www.onyinyeilechukwu.com"]
  validation_method         = "DNS"

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_route53_record" "eks_cert_validation" {
  for_each = {
    for o in aws_acm_certificate.eks_cert.domain_validation_options : o.domain_name => o
  }

  zone_id         = data.aws_route53_zone.otel_domain.zone_id
  name            = each.value.resource_record_name
  type            = each.value.resource_record_type
  records         = [each.value.resource_record_value]
  ttl             = 60
  allow_overwrite = true
}

resource "aws_acm_certificate_validation" "eks_cert" {
  certificate_arn         = aws_acm_certificate.eks_cert.arn
  validation_record_fqdns = [for r in aws_route53_record.eks_cert_validation : r.fqdn]
}

# Pod Identity: lets chosen pods use an IAM role
resource "aws_eks_addon" "pod_identity" {
  cluster_name = aws_eks_cluster.otel.name
  addon_name   = "eks-pod-identity-agent"

  depends_on = [aws_eks_node_group.otel]
}

# AWS Load Balancer Controller: IAM role, used by its pod through Pod Identity
resource "aws_iam_policy" "lb_controller" {
  name   = "otel-eks-lb-controller"
  policy = file("${path.module}/lb-controller-policy.json")
}

resource "aws_iam_role" "lb_controller" {
  name = "otel-eks-lb-controller"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect    = "Allow"
        Principal = { Service = "pods.eks.amazonaws.com" }
        Action    = ["sts:AssumeRole", "sts:TagSession"]
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "lb_controller" {
  role       = aws_iam_role.lb_controller.name
  policy_arn = aws_iam_policy.lb_controller.arn
}

resource "aws_eks_pod_identity_association" "lb_controller" {
  cluster_name    = aws_eks_cluster.otel.name
  namespace       = "kube-system"
  service_account = "aws-load-balancer-controller"
  role_arn        = aws_iam_role.lb_controller.arn
}

# ExternalDNS: IAM role, so it can point the domain at the load balancer
resource "aws_iam_role" "external_dns" {
  name = "otel-eks-external-dns"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect    = "Allow"
        Principal = { Service = "pods.eks.amazonaws.com" }
        Action    = ["sts:AssumeRole", "sts:TagSession"]
      }
    ]
  })
}

resource "aws_iam_role_policy" "external_dns" {
  name = "otel-eks-external-dns"
  role = aws_iam_role.external_dns.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = "route53:ChangeResourceRecordSets"
        Resource = data.aws_route53_zone.otel_domain.arn
      },
      {
        Effect   = "Allow"
        Action   = ["route53:ListHostedZones", "route53:ListResourceRecordSets", "route53:ListTagsForResources"]
        Resource = "*"
      }
    ]
  })
}

resource "aws_eks_pod_identity_association" "external_dns" {
  cluster_name    = aws_eks_cluster.otel.name
  namespace       = "external-dns"
  service_account = "external-dns"
  role_arn        = aws_iam_role.external_dns.arn
}

output "connect_kubectl" {
  value = "aws eks update-kubeconfig --region us-east-1 --name ${aws_eks_cluster.otel.name}"
}

output "vpc_id" {
  value = aws_vpc.eks_vpc.id
}

output "certificate_arn" {
  value = aws_acm_certificate_validation.eks_cert.certificate_arn
}

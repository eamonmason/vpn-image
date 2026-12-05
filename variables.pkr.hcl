variable "instance_type" {
  type    = string
  default = "t4g.small"
}

variable "source_ami" {
  type        = string
  description = "Base AMI ID: the newest AL2023 arm64 AMI on the highest kernel line. Resolve it with: bash scripts/resolve-base-ami.sh <region>"
}

variable "region" {
  type    = string
  default = "eu-west-1"
}

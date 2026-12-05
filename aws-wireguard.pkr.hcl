packer {
  required_plugins {
    amazon = {
      version = ">= 0.0.2"
      source  = "github.com/hashicorp/amazon"
    }
  }
}

locals {
  packerstarttime = formatdate("YYYY-MM-DD-hhmm", timestamp())
}

data "amazon-ami" "amazon-linux" {
  # Without this the lookup uses the shell's default region (AWS_REGION), which
  # can differ from var.region and return an AMI ID that does not exist where the
  # build runs. CI only worked because it sets AWS_REGION to the same region.
  region = var.region

  filters = {
    name                = "al2023-ami-2023*-arm64"
    architecture        = "arm64"
    root-device-type    = "ebs"
    virtualization-type = "hvm"
  }
  owners      = ["amazon"]
  most_recent = true
}


source "amazon-ebs" "al" {
  ami_name                                  = "wireguard-server-${local.packerstarttime}"
  instance_type                             = "${var.instance_type}"
  region                                    = "${var.region}"
  source_ami                                = data.amazon-ami.amazon-linux.id
  ssh_username                              = "ec2-user"
  associate_public_ip_address               = true
  temporary_security_group_source_public_ip = true

  # Recorded so the scheduled workflow can tell whether a newer Amazon Linux
  # 2023 AMI has been released since this image was built.
  tags = {
    BaseAmiId   = data.amazon-ami.amazon-linux.id
    BaseAmiName = data.amazon-ami.amazon-linux.name
  }
}


build {
  name = "wireguard-packer"
  sources = [
    "source.amazon-ebs.al"
  ]
  provisioner "shell" {
    pause_before = "30s"
    inline       = ["mkdir /tmp/provisioning-scripts"]
  }

  provisioner "file" {
    sources     = ["scripts/install-wireguard.sh", "scripts/wg0.conf.template", "scripts/render-wg0.sh"]
    destination = "/tmp/provisioning-scripts/"
  }

  provisioner "shell" {
    inline  = ["sudo /tmp/provisioning-scripts/install-wireguard.sh"]
    timeout = "5m"
  }

  # Compatibility gate. If any check fails the build fails before an AMI is
  # created, so nothing is published. See scripts/test-image.sh.
  provisioner "file" {
    source      = "scripts/test-image.sh"
    destination = "/home/ec2-user/test-image.sh"
  }

  provisioner "shell" {
    inline  = ["sudo bash /home/ec2-user/test-image.sh pre-reboot"]
    timeout = "5m"
  }

  provisioner "shell" {
    inline            = ["sudo systemctl reboot"]
    expect_disconnect = true
  }

  # Same checks again after a real reboot, plus a check that no key was baked in.
  provisioner "shell" {
    pause_before = "60s"
    inline       = ["sudo bash /home/ec2-user/test-image.sh post-reboot"]
    timeout      = "5m"
  }

  provisioner "shell" {
    inline = ["rm -f /home/ec2-user/test-image.sh"]
  }

  post-processor "manifest" {
    output     = "manifest.json"
    strip_path = true
  }
}
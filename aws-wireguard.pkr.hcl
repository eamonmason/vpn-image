packer {
  required_plugins {
    amazon = {
      version = "~> 1.8"
      source  = "github.com/hashicorp/amazon"
    }
  }
}

locals {
  packerstarttime = formatdate("YYYY-MM-DD-hhmm", timestamp())
}

source "amazon-ebs" "al" {
  ami_name                                  = "wireguard-server-${local.packerstarttime}"
  instance_type                             = "${var.instance_type}"
  region                                    = "${var.region}"
  source_ami                                = var.source_ami
  ssh_username                              = "ec2-user"
  associate_public_ip_address               = true
  temporary_security_group_source_public_ip = true

  # Recorded so the scheduled workflow can tell whether a newer Amazon Linux
  # 2023 AMI (or kernel line) has been released since this image was built.
  tags = {
    BaseAmiId = var.source_ami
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
    sources     = ["scripts/install-wireguard.sh", "scripts/wg0.conf.template", "scripts/render-wg0.sh", "scripts/install-amneziawg.sh", "scripts/awg0.sh", "scripts/awg0.service"]
    destination = "/tmp/provisioning-scripts/"
  }

  # Before install-wireguard.sh, which deletes the provisioning directory.
  # Compiles from source, so it needs longer than the other steps.
  provisioner "shell" {
    inline  = ["sudo bash /tmp/provisioning-scripts/install-amneziawg.sh"]
    timeout = "15m"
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

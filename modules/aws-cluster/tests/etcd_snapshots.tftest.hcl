# SPDX-License-Identifier: Apache-2.0
# The cluster module passes the snapshot input to the control plane and gives the server token.
mock_provider "aws" {
  mock_data "aws_ec2_instance_type" {
    defaults = {
      supported_architectures = ["x86_64"]
      default_vcpus           = 2
      memory_size             = 8192
    }
  }
}

variables {
  cluster_name          = "example"
  aws_region            = "eu-west-1"
  allowed_ingress_cidrs = ["10.0.0.0/8"]
  subnet_id             = "subnet-abc"
  os_image_ami_id       = "ami-0123456789abcdef0"
  # The destroy after an apply would otherwise call the AWS CLI.
  orphan_volume_cleanup = false
}

run "the_input_and_the_token_pass_through" {
  command = apply

  variables {
    etcd_snapshot_s3 = { bucket = "snapshots" }
  }

  assert {
    condition     = output.cluster_token == module.control_plane.cluster_token && length(output.cluster_token) == 48
    error_message = "a restore on a new host needs the server token"
  }
  assert {
    condition = nonsensitive(anytrue([
      for f in yamldecode(base64gunzip(module.control_plane.connectivity_user_data_base64)).write_files :
      strcontains(base64decode(f.content), "\"etcd-s3-folder\": \"example/\"")
    ]))
    error_message = "the snapshot input must reach the control plane"
  }
}

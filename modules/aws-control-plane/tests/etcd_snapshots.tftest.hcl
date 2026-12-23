# SPDX-License-Identifier: Apache-2.0
# Off-node etcd snapshots on AWS: the node role gives access, so no key pair is rendered.
mock_provider "aws" {}

# Fixed tokens, so the user data is known when the assertions read it.
override_resource {
  target = random_password.server_token
  values = { result = "server-token-for-the-snapshot-test" }
}

override_resource {
  target = random_password.agent_token
  values = { result = "agent-token-for-the-snapshot-test" }
}

override_data {
  target = data.aws_subnet.selected
  values = { availability_zone = "eu-west-1a", vpc_id = "vpc-mock" }
}

variables {
  os_image_ami_id             = "ami-0123456789abcdef0"
  cluster_name                = "example"
  aws_region                  = "eu-west-1"
  allowed_ingress_cidrs       = ["10.0.0.0/8"]
  subnet_id                   = "subnet-abc"
  control_plane_count         = 3
  endpoint_mode               = "static"
  static_registration_address = "cp.example.example.test"
  control_plane_subnets = {
    "eu-west-1a" = "subnet-az-a"
    "eu-west-1b" = "subnet-az-b"
    "eu-west-1c" = "subnet-az-c"
  }
}

run "no_snapshot_access_by_default" {
  command = plan

  assert {
    condition     = length(aws_iam_role_policy.etcd_snapshots) == 0
    error_message = "the node role must not reach a bucket unless asked"
  }
}

run "every_server_uploads_to_the_folder_that_the_role_may_use" {
  command = apply

  variables {
    etcd_snapshot_s3 = { bucket = "snapshots" }
  }

  assert {
    condition = nonsensitive(alltrue([
      for k in ["0", "1", "2"] : yamldecode(one([
        for f in yamldecode(module.node_bootstrap[k].cloud_init_user_data).write_files :
        base64decode(f.content) if f.path == "/etc/rancher/rke2/config.yaml.d/35-etcd-snapshot-s3.yaml"
        ])) == {
        etcd-s3                     = true
        etcd-s3-bucket              = "snapshots"
        etcd-s3-folder              = "example/"
        etcd-s3-region              = "eu-west-1"
        etcd-s3-retention           = 30
        etcd-snapshot-schedule-cron = "0 */12 * * *"
      }
    ]))
    error_message = "every server must upload to the cluster's folder, in the cluster's region, without a key pair"
  }
  assert {
    condition = jsondecode(aws_iam_role_policy.etcd_snapshots[0].policy).Statement == [
      { Effect = "Allow", Action = "s3:ListBucket", Resource = "arn:aws:s3:::snapshots" },
      { Effect = "Allow", Action = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"], Resource = "arn:aws:s3:::snapshots/example/*" },
    ]
    error_message = "the role must read, write and delete objects only in the folder that the servers upload to"
  }
}

run "a_folder_and_region_of_your_own_are_kept" {
  command = apply

  variables {
    etcd_snapshot_s3 = { bucket = "snapshots", folder = "site-a/example", region = "eu-central-1" }
  }

  assert {
    condition     = local.etcd_snapshot_s3.region == "eu-central-1" && local.etcd_snapshot_s3.folder == "site-a/example"
    error_message = "the caller's folder and region must win over the defaults"
  }
  assert {
    condition     = jsondecode(aws_iam_role_policy.etcd_snapshots[0].policy).Statement[1].Resource == "arn:aws:s3:::snapshots/site-a/example/*"
    error_message = "the policy must follow the caller's folder"
  }
}

run "the_server_token_is_an_output" {
  command = apply

  assert {
    condition     = output.cluster_token == "server-token-for-the-snapshot-test"
    error_message = "a restore on a new host needs the server token"
  }
}

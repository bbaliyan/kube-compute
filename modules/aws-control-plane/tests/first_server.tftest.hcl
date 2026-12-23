# SPDX-License-Identifier: Apache-2.0
# Only the plan that creates the server token renders a first server that starts a new
# cluster. The runs share one state and run in order. A mock cannot show the boot of a node:
# tests/check-boot-steps.sh runs the steps.
mock_provider "aws" {}

variables {
  os_image_ami_id             = "ami-0123456789abcdef0"
  cluster_name                = "demo"
  aws_region                  = "eu-west-1"
  allowed_ingress_cidrs       = ["10.0.0.0/8"]
  subnet_id                   = "subnet-abc"
  control_plane_count         = 3
  endpoint_mode               = "static"
  static_registration_address = "cp.demo.example.test"
  control_plane_subnets = {
    "eu-west-1a" = "subnet-az-a"
    "eu-west-1b" = "subnet-az-b"
    "eu-west-1c" = "subnet-az-c"
  }
}

run "a_new_cluster_needs_no_input" {
  command = apply

  override_data {
    target = data.aws_subnet.selected
    values = { availability_zone = "eu-west-1a", vpc_id = "vpc-mock" }
  }

  assert {
    condition     = contains(module.node_bootstrap["0"].boot_steps, "start-server-init") && !contains(module.node_bootstrap["0"].boot_steps, "rejoin-probe")
    error_message = "the first server of a new cluster must start etcd, with no input and no wait for a peer"
  }
}

run "wait_for_a_later_plan" {
  module {
    source = "./tests/later-plan"
  }
}

run "a_replaced_first_server_must_find_a_peer" {
  command = plan

  assert {
    condition = module.node_bootstrap["0"].boot_steps == [
      "kubelet-reserved",
      "graceful-shutdown",
      "prelude",
      "skew-check",
      "rejoin-probe",
      "node-config-server",
      "api-skew-check",
      "start-server-join",
      "wait-ready-server",
      "finish",
      "os-auto-updates",
    ]
    error_message = "after the first apply, the first server must join a peer and run no step that starts a cluster"
  }
  assert {
    condition = anytrue([
      for f in yamldecode(module.node_bootstrap["0"].cloud_init_user_data).write_files :
      strcontains(base64decode(f.content), "NODE_ROLE='server-join'") && strcontains(base64decode(f.content), "REJOIN_PROBE_ADDRESSES='cp.demo.example.test'") && strcontains(base64decode(f.content), "REGISTRATION_ADDRESS='cp.demo.example.test'")
      if f.path == "/opt/kube-compute/node.env"
    ])
    error_message = "a replaced first server must probe the name that leads to its peers"
  }
}

run "a_new_server_token_starts_a_new_cluster" {
  command = plan

  plan_options {
    replace = [random_password.server_token]
  }

  assert {
    condition     = contains(module.node_bootstrap["0"].boot_steps, "start-server-init")
    error_message = "to replace the server token is the way to ask for a new cluster"
  }
}

run "a_single_node_always_starts_its_own_cluster" {
  command = plan

  variables {
    control_plane_count = 1
  }

  assert {
    condition     = contains(module.node_bootstrap["0"].boot_steps, "start-server-init") && !contains(module.node_bootstrap["0"].boot_steps, "rejoin-probe")
    error_message = "a single node has no peer, so a replaced one must start a cluster again"
  }
}

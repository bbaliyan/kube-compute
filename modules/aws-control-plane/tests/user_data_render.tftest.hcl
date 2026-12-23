# SPDX-License-Identifier: Apache-2.0
# Pins the rendered user data of every control-plane node to a known hash, so a
# refactor of how it is built cannot change what a node boots with. The tokens
# are fixed, and the registration address is static, so the render is stable.
mock_provider "aws" {}

override_resource {
  target = random_password.server_token
  values = { result = "server-token-for-the-render-test" }
}

override_resource {
  target = random_password.agent_token
  values = { result = "agent-token-for-the-render-test" }
}

override_data {
  target = data.aws_subnet.selected
  values = { availability_zone = "eu-west-1a", vpc_id = "vpc-mock" }
}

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

run "user_data_is_unchanged" {
  command = apply

  assert {
    condition     = sha256(aws_instance.control_plane["0"].user_data_base64) == "0975210f79a4cbd2950839e86613f7ab4154bf6a759f69fe78f75be9de772de9"
    error_message = "the genesis user data must render as before: got ${try(nonsensitive(sha256(aws_instance.control_plane["0"].user_data_base64)), "?")}"
  }

  assert {
    condition     = sha256(aws_instance.control_plane["1"].user_data_base64) == "88d1839bb6c9a5bbe5f2aaf8e0e18588f407fd0a57d3d2c97e0e03b08c5bc9cb"
    error_message = "the second node user data must render as before: got ${try(nonsensitive(sha256(aws_instance.control_plane["1"].user_data_base64)), "?")}"
  }

  assert {
    condition     = sha256(aws_instance.control_plane["2"].user_data_base64) == "7a818037eaa9f0555e7ef0e0226cf60c7b0321ef646b6cf912c1a7f05b0a2bed"
    error_message = "the third node user data must render as before: got ${try(nonsensitive(sha256(aws_instance.control_plane["2"].user_data_base64)), "?")}"
  }
}

run "every_server_carries_the_agent_token" {
  command = apply

  assert {
    condition = alltrue([
      for k in ["0", "1", "2"] : anytrue([
        for f in yamldecode(module.node_bootstrap[k].cloud_init_user_data).write_files :
        strcontains(base64decode(f.content), "agent-token: \"agent-token-for-the-render-test\"\n")
        if f.path == "/etc/rancher/rke2/config.yaml"
      ])
    ])
    error_message = "every control-plane node must carry the agent-token: a joined server with a different value fails after a restart"
  }
  assert {
    condition = alltrue([
      for k in ["0", "1", "2"] :
      !strcontains(module.node_bootstrap[k].cloud_init_user_data, "agent-token-for-the-render-test")
    ])
    error_message = "the agent token must not appear as plaintext in the cloud-init payload"
  }
}

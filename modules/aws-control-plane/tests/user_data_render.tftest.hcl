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
    condition     = sha256(aws_instance.control_plane["0"].user_data_base64) == "f73ff85a75436c5c74669f8415274fac9e2fe0c5d4d19163867024a2560e2b63"
    error_message = "the genesis user data must render as before: got ${try(nonsensitive(sha256(aws_instance.control_plane["0"].user_data_base64)), "?")}"
  }

  assert {
    condition     = sha256(aws_instance.control_plane["1"].user_data_base64) == "a88f9bb93a3026f6bc5280009f525dde4bcc62828fa5c8abdd2514063acb8963"
    error_message = "the second node user data must render as before: got ${try(nonsensitive(sha256(aws_instance.control_plane["1"].user_data_base64)), "?")}"
  }

  assert {
    condition     = sha256(aws_instance.control_plane["2"].user_data_base64) == "f8e853ca14c824c5fb072039da7914fc48aac0e442a623af6d789f52085400e7"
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

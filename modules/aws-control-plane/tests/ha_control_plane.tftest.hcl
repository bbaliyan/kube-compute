# SPDX-License-Identifier: Apache-2.0
# aws_lb/aws_lb_target_group's arn attribute is fed straight back into other resources'
# load_balancer_arn/target_group_arn arguments, which the AWS provider's own schema validates
# as ARN-shaped — the mock provider's default random string for a computed "arn" attribute
# fails that validation. Static, valid-looking ARNs sidestep it (mirrors the aws_launch_template
# mock_resource pattern already used in aws-node-pool/tests/pool.tftest.hcl).
mock_provider "aws" {
  mock_resource "aws_lb" {
    defaults = { arn = "arn:aws:elasticloadbalancing:eu-west-1:123456789012:loadbalancer/net/cp-lb-mock/1234567890123456" }
  }
  mock_resource "aws_lb_target_group" {
    defaults = { arn = "arn:aws:elasticloadbalancing:eu-west-1:123456789012:targetgroup/cp-tg-mock/1234567890123456" }
  }
}

variables {
  os_image_ami_id       = "ami-0123456789abcdef0"
  cluster_name          = "example"
  aws_region            = "eu-west-1"
  allowed_ingress_cidrs = ["10.0.0.0/8"]
  subnet_id             = "subnet-abc"
}

run "control_plane_count_3_places_one_per_az_behind_nlb" {
  command = plan
  variables {
    control_plane_count = 3
    control_plane_subnets = {
      "eu-west-1a" = "subnet-az-a"
      "eu-west-1b" = "subnet-az-b"
      "eu-west-1c" = "subnet-az-c"
    }
  }
  assert {
    condition     = length(aws_instance.control_plane) == 3
    error_message = "control_plane_count=3 must plan the genesis node plus 2 additional control-plane nodes"
  }
  assert {
    condition = alltrue([
      for node in values(aws_instance.control_plane) :
      node.root_block_device[0].delete_on_termination
    ])
    error_message = "every control-plane node's root volume must be deleted with its instance"
  }
  assert {
    condition     = length(aws_lb.control_plane) == 1
    error_message = "control_plane_count=3 must plan an internal NLB"
  }
  assert {
    condition     = aws_lb.control_plane[0].internal == true
    error_message = "the control-plane NLB must be internal"
  }
  assert {
    condition     = aws_lb.control_plane[0].load_balancer_type == "network"
    error_message = "the control-plane LB must be a Network Load Balancer"
  }
  assert {
    condition     = aws_security_group.cluster.vpc_id == data.aws_subnet.control_plane_genesis[0].vpc_id
    error_message = "in HA mode, the cluster SG must be created in the same VPC as the control-plane subnets, not the unused single-node fallback"
  }
}

run "control_plane_count_5_places_one_per_az" {
  command = plan
  variables {
    control_plane_count = 5
    control_plane_subnets = {
      "eu-west-1a" = "subnet-az-a"
      "eu-west-1b" = "subnet-az-b"
      "eu-west-1c" = "subnet-az-c"
      "eu-west-1d" = "subnet-az-d"
      "eu-west-1e" = "subnet-az-e"
    }
  }
  assert {
    condition     = length(aws_instance.control_plane) == 5
    error_message = "control_plane_count=5 must plan the genesis node plus 4 additional control-plane nodes"
  }
}

run "control_plane_count_5_round_robins_when_fewer_than_five_azs" {
  command = plan
  variables {
    control_plane_count = 5
    control_plane_subnets = {
      "eu-west-1a" = "subnet-az-a"
      "eu-west-1b" = "subnet-az-b"
      "eu-west-1c" = "subnet-az-c"
    }
  }
  assert {
    condition     = length(aws_instance.control_plane) == 5
    error_message = "control_plane_count=5 with only 3 AZs available must still plan 5 nodes total (genesis + 4 additional), cycling through the 3 AZs rather than failing"
  }
  assert {
    condition     = length(aws_lb.control_plane[0].subnets) == 3
    error_message = "the NLB must list each distinct AZ's subnet exactly once, even when control_plane_count exceeds the number of available AZs — AWS's real NLB API rejects duplicate/repeated subnets"
  }
}

run "empty_control_plane_subnets_map_declines_cleanly" {
  command = plan
  variables {
    control_plane_count   = 3
    control_plane_subnets = {}
  }
  expect_failures = [aws_instance.control_plane]
}

run "fewer_than_three_azs_declines" {
  command = plan
  variables {
    control_plane_count = 3
    control_plane_subnets = {
      "eu-west-1a" = "subnet-az-a"
      "eu-west-1b" = "subnet-az-b"
    }
  }
  expect_failures = [aws_instance.control_plane]
}

run "ha_registration_address_is_nlb_and_refs_include_all_nodes" {
  command = plan
  variables {
    control_plane_count = 3
    control_plane_subnets = {
      "eu-west-1a" = "subnet-az-a"
      "eu-west-1b" = "subnet-az-b"
      "eu-west-1c" = "subnet-az-c"
    }
  }
  assert {
    condition     = output.registration_address == aws_lb.control_plane[0].dns_name
    error_message = "for control_plane_count > 1, registration_address must be the NLB's dns_name, not a node IP"
  }
  assert {
    condition     = length(keys(output.control_plane_node_refs)) == 3
    error_message = "control_plane_node_refs must include all 3 control-plane nodes, not just the genesis one"
  }
}

# Applied, not planned: the join URL and the attachments hold values that only exist after apply.
run "load_balancer_serves_every_port_the_nodes_join_on" {
  command = apply
  variables {
    control_plane_count = 3
    control_plane_subnets = {
      "eu-west-1a" = "subnet-az-a"
      "eu-west-1b" = "subnet-az-b"
      "eu-west-1c" = "subnet-az-c"
    }
  }
  assert {
    condition = alltrue([
      for node in ["1", "2"] : anytrue([
        for f in yamldecode(base64gunzip(aws_instance.control_plane[node].user_data_base64)).write_files :
        strcontains(base64decode(f.content), "server: https://${aws_lb.control_plane[0].dns_name}:")
      ])
    ])
    error_message = "every joining server must dial the load balancer"
  }
  assert {
    condition = length(setsubtract(
      flatten([
        for node in values(aws_instance.control_plane) : [
          for f in yamldecode(base64gunzip(node.user_data_base64)).write_files :
          regexall("server: https://[^:\\s]+:([0-9]+)", base64decode(f.content))
        ]
      ]),
      [for listener in aws_lb_listener.control_plane : tostring(listener.port)]
    )) == 0
    error_message = "the load balancer must listen on the port of every join URL in the user data"
  }
  assert {
    condition     = toset([for listener in aws_lb_listener.control_plane : tostring(listener.port)]) == toset(["6443", "9345"])
    error_message = "the load balancer must listen on 6443 (Kubernetes API) and 9345 (join)"
  }
  assert {
    condition = alltrue([
      for target_group in aws_lb_target_group.control_plane :
      target_group.health_check[0].port == tostring(target_group.port)
    ])
    error_message = "each target group must check the port that it forwards to"
  }
  assert {
    condition = toset([
      for attachment in aws_lb_target_group_attachment.control_plane : "${attachment.target_id}:${attachment.port}"
      ]) == toset([
      for pair in setproduct(values(aws_instance.control_plane)[*].id, ["6443", "9345"]) : "${pair[0]}:${pair[1]}"
    ])
    error_message = "every control-plane node must be a target on both ports"
  }
  assert {
    condition     = aws_lb.control_plane[0].enable_cross_zone_load_balancing == true
    error_message = "cross-zone load balancing must be on: without it, one unhealthy port on a zone's only server takes that zone out of DNS for both ports"
  }
}

run "load_balancer_security_group_admits_nodes_and_clients" {
  command = apply
  variables {
    control_plane_count   = 3
    allowed_ingress_cidrs = ["10.0.0.0/8", "172.16.0.0/12"]
    control_plane_subnets = {
      "eu-west-1a" = "subnet-az-a"
      "eu-west-1b" = "subnet-az-b"
      "eu-west-1c" = "subnet-az-c"
    }
  }
  assert {
    condition     = aws_lb.control_plane[0].security_groups == toset([aws_security_group.load_balancer[0].id])
    error_message = "the load balancer must have its own security group: AWS cannot add the first one later"
  }
  assert {
    condition = toset([
      for rule in aws_vpc_security_group_ingress_rule.load_balancer_cluster : "${rule.referenced_security_group_id}:${rule.from_port}-${rule.to_port}"
      ]) == toset([
      for port in ["6443", "9345"] : "${aws_security_group.cluster.id}:${port}-${port}"
    ])
    error_message = "cluster members must reach the load balancer on both ports"
  }
  assert {
    condition = toset([
      for rule in aws_vpc_security_group_ingress_rule.load_balancer_clients : "${rule.cidr_ipv4}:${rule.from_port}-${rule.to_port}"
    ]) == toset(["10.0.0.0/8:6443-6443", "172.16.0.0/12:6443-6443"])
    error_message = "allowed_ingress_cidrs must reach the Kubernetes API through the load balancer, and never the join port"
  }
  assert {
    condition = toset([
      for rule in aws_vpc_security_group_egress_rule.load_balancer : "${rule.referenced_security_group_id}:${rule.from_port}-${rule.to_port}"
      ]) == toset([
      for port in ["6443", "9345"] : "${aws_security_group.node.id}:${port}-${port}"
    ])
    error_message = "the load balancer must reach the control-plane nodes on both ports, for traffic and health checks"
  }
  assert {
    condition = toset([
      for rule in aws_vpc_security_group_ingress_rule.node_load_balancer : "${rule.referenced_security_group_id}:${rule.from_port}-${rule.to_port}"
      ]) == toset([
      for port in ["6443", "9345"] : "${aws_security_group.load_balancer[0].id}:${port}-${port}"
    ])
    error_message = "the control-plane nodes must admit the load balancer on both ports"
  }
  assert {
    condition     = alltrue([for target_group in aws_lb_target_group.control_plane : target_group.preserve_client_ip == "false"])
    error_message = "client IP preservation must be off: with it on, a node that the load balancer sends back to itself times out"
  }
}

run "load_balancer_stays_closed_to_clients_without_the_api_port" {
  command = plan
  variables {
    control_plane_count = 3
    ingress_ports       = [80, 443]
    control_plane_subnets = {
      "eu-west-1a" = "subnet-az-a"
      "eu-west-1b" = "subnet-az-b"
      "eu-west-1c" = "subnet-az-c"
    }
  }
  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.load_balancer_clients) == 0
    error_message = "without 6443 in ingress_ports, only cluster members may reach the load balancer"
  }
}

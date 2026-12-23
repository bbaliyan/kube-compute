# SPDX-License-Identifier: Apache-2.0
# Only the plan that creates the server token renders a first server that starts a new
# cluster. The runs share one state and run in order. A mock cannot show the boot of a node:
# tests/check-boot-steps.sh runs the steps.
mock_provider "proxmox" {
  mock_resource "proxmox_virtual_environment_file" {
    defaults = { id = "local:snippets/demo.yaml" }
  }
  mock_resource "proxmox_virtual_environment_vm" {
    defaults = {
      vm_id          = 100
      ipv4_addresses = [["192.168.1.10", "127.0.0.1"]]
    }
  }
}

variables {
  cluster_name           = "demo"
  proxmox_node           = "pve"
  vm_cores               = 4
  vm_memory_mb           = 8192
  vm_disk_gb             = 50
  control_plane_count    = 3
  cluster_domain         = "example.test"
  cluster_network_cidr   = "192.168.1.0/24"
  allowed_ingress_cidrs  = ["192.168.1.0/24"]
  proxmox_template_vm_id = 9000
  dns_server_address     = "192.168.1.53"
  tsig_key_name          = "kube-compute"
  tsig_key_secret        = "ZmFrZXNlY3JldA=="
}

run "a_new_cluster_needs_no_input" {
  command = apply

  # The apply would otherwise run nsupdate against the DNS server of the test.
  override_module {
    target  = module.dns_registration
    outputs = { fqdn = "api.demo.example.test.", record_created = true }
  }

  override_module {
    target  = module.dns_registration_wildcard
    outputs = { fqdn = "*.demo.example.test.", record_created = true }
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
      "dns-self-register",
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
      strcontains(base64decode(f.content), "NODE_ROLE='server-join'") && strcontains(base64decode(f.content), "REJOIN_PROBE_ADDRESSES='api.demo.example.test'") && strcontains(base64decode(f.content), "REGISTRATION_ADDRESS=''")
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

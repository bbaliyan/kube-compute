# SPDX-License-Identifier: Apache-2.0
# extra_node_labels reaches the RKE2 config of every control-plane node, and without it
# the first-boot user data does not change. user_data_render.tftest.hcl pins the three
# node render; this file pins the single node one.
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

# An apply would otherwise run nsupdate against the test's DNS server.
override_module {
  target  = module.dns_registration
  outputs = { fqdn = "api.demo.example.test.", record_created = true }
}

override_module {
  target  = module.dns_registration_wildcard
  outputs = { fqdn = "*.demo.example.test.", record_created = true }
}

override_resource {
  target = random_password.server_token
  values = { result = "server-token-for-the-render-test" }
}

override_resource {
  target = random_password.agent_token
  values = { result = "agent-token-for-the-render-test" }
}

variables {
  cluster_name           = "demo"
  proxmox_node           = "pve"
  vm_cores               = 4
  vm_memory_mb           = 8192
  vm_disk_gb             = 50
  cluster_domain         = "example.test"
  cluster_network_cidr   = "192.168.1.0/24"
  allowed_ingress_cidrs  = ["192.168.1.0/24"]
  proxmox_template_vm_id = 9000
  dns_server_address     = "192.168.1.53"
  tsig_key_name          = "kube-compute"
  tsig_key_secret        = "ZmFrZXNlY3JldA=="
}

# First, so that node 0 renders as server-init and nodes 1 and 2 as server-join.
run "three_servers_carry_the_labels" {
  command = apply

  variables {
    control_plane_count = 3
    extra_node_labels = {
      "topology.kubernetes.io/region" = "example-region"
      "topology.kubernetes.io/zone"   = "example-zone"
    }
  }

  assert {
    condition = alltrue([
      for k in ["0", "1", "2"] : anytrue([
        for f in yamldecode(proxmox_virtual_environment_file.node_init[k].source_raw[0].data).write_files :
        try(join(",", yamldecode(base64decode(f.content))["node-label"]), "") == "topology.kubernetes.io/region=example-region,topology.kubernetes.io/zone=example-zone"
        if f.path == "/etc/rancher/rke2/config.yaml"
      ])
    ])
    error_message = "every one of the three control-plane nodes must have both labels under node-label in config.yaml"
  }
}

run "a_single_server_carries_the_labels" {
  command = apply

  variables {
    control_plane_count = 1
    extra_node_labels   = { "topology.kubernetes.io/zone" = "example-zone" }
  }

  assert {
    condition = anytrue([
      for f in yamldecode(proxmox_virtual_environment_file.node_init["0"].source_raw[0].data).write_files :
      try(join(",", yamldecode(base64decode(f.content))["node-label"]), "") == "topology.kubernetes.io/zone=example-zone"
      if f.path == "/etc/rancher/rke2/config.yaml"
    ])
    error_message = "the single control-plane node must have the label under node-label in config.yaml"
  }
}

run "no_labels_leaves_a_single_server_as_before" {
  command = apply

  variables {
    control_plane_count = 1
  }

  assert {
    condition     = sha256(proxmox_virtual_environment_file.node_init["0"].source_raw[0].data) == "42fec64236cbc2dfca33db34499a17872b387a0ee1f2a4529195f4f2ab1aae6b"
    error_message = "without labels the user data must render as before: got ${try(nonsensitive(sha256(proxmox_virtual_environment_file.node_init["0"].source_raw[0].data)), "?")}"
  }
}

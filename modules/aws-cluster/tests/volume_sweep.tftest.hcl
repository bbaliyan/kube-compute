# SPDX-License-Identifier: Apache-2.0
# The sweep is a destroy-time provisioner. The last runs replace the resource, so the real
# script runs against tests/stubs/aws, which `make` puts first in PATH. The stub's table
# holds the volumes. Without the stub, the opt-in run fails.
# Not tested: the wait for volumes that are still detaching, because the stub has none.

mock_provider "aws" {
  mock_resource "aws_launch_template" {
    defaults = { id = "lt-0123456789abcdef0" }
  }
  mock_data "aws_ec2_instance_type" {
    defaults = {
      supported_architectures = ["x86_64"]
      default_vcpus           = 2
      memory_size             = 8192
    }
  }
}

# A known id, so that the stub can hold volumes of this cluster and of another one.
override_resource {
  target = terraform_data.volume_sweep
  values = { id = "11111111-1111-1111-1111-111111111111" }
}

variables {
  os_image_name         = "kube-image-*"
  cluster_name          = "example"
  aws_region            = "eu-west-1"
  allowed_ingress_cidrs = ["10.0.0.0/8"]
  subnet_id             = "subnet-abc"
  os_image_ami_id       = "ami-0123456789abcdef0"
}

run "the_sweep_runs_in_the_region_of_the_cluster" {
  command = plan

  assert {
    condition     = local.platform_extra_helm_parameters.clusterId == terraform_data.volume_sweep.id
    error_message = "the platform must tag volumes with the id that the sweep looks for"
  }

  assert {
    condition     = terraform_data.volume_sweep.input.region == "eu-west-1"
    error_message = "volumes are regional; a sweep pointed at the wrong region silently deletes nothing"
  }

  assert {
    condition     = terraform_data.volume_sweep.input.enabled == false
    error_message = "a destroy must keep every data volume unless the caller asks for the sweep"
  }
}

run "turning_it_on_reaches_the_provisioner" {
  command = plan

  variables {
    orphan_volume_cleanup = true
  }

  assert {
    condition     = terraform_data.volume_sweep.input.enabled == true
    error_message = "the switch must reach the provisioner through input"
  }
}

# The sweep is created with the cluster, so anything the control plane reads that depends on it
# is deferred to apply. Choosing a subnet from subnet_names reads the cluster's existing control
# plane and counts on what it finds, which cannot be counted once deferred.
run "a_new_cluster_choosing_its_subnet_still_plans" {
  command = plan

  override_data {
    target = module.control_plane.data.aws_subnet.by_name
    values = { id = "subnet-pool123", available_ip_address_count = 250 }
  }

  variables {
    subnet_id    = null
    subnet_names = ["private-az1", "private-az2"]
  }

  assert {
    condition     = module.control_plane.subnet_id == "subnet-pool123"
    error_message = "a fresh cluster must plan when its subnet is chosen from subnet_names"
  }
}

run "create_with_the_default" {
  plan_options {
    target = [terraform_data.volume_sweep]
  }
}

run "the_default_sweeps_nothing" {
  variables {
    orphan_volume_cleanup = true
  }

  plan_options {
    target  = [terraform_data.volume_sweep]
    replace = [terraform_data.volume_sweep]
  }

  assert {
    condition     = !fileexists("${path.module}/.terraform/deleted-volumes")
    error_message = "a destroy with the default must not call delete-volume"
  }
}

# The state now has the switch on, and a destroy reads the state.
run "the_opt_in_deletes_only_the_marked_volumes_of_this_cluster" {
  variables {
    orphan_volume_cleanup = false
  }

  plan_options {
    target  = [terraform_data.volume_sweep]
    replace = [terraform_data.volume_sweep]
  }

  assert {
    condition     = file("${path.module}/.terraform/deleted-volumes") == "vol-delete\n"
    error_message = "the sweep must delete the marked volume of this cluster and keep the Retain volume, the untagged volume and the volume of another cluster with the same name"
  }
}

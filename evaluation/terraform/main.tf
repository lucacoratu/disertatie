data "openstack_networking_network_v2" "external" {
  name = var.external_network_name
}

# The project of the credentials, used to find its own "default" security group (an admin user can
# see the "default" security groups of all the projects)
data "openstack_identity_auth_scope_v3" "current" {
  name = "current"
}

data "openstack_networking_secgroup_v2" "default" {
  name      = "default"
  tenant_id = data.openstack_identity_auth_scope_v3.current.project_id
}

data "openstack_images_image_v2" "image" {
  name        = var.image_name
  most_recent = true
}

# ---------------------------------------------------------------- virtual machines of the setup
# Every virtual machine is described here once; the ports, the instances, the floating IPs, the
# Ansible inventory and the outputs are generated from this map.
#   group:           the Ansible inventory group
# Every virtual machine uses only the "default" security group of the project (no rules are created:
# its ingress rules are expected to allow all the traffic)
locals {
  fixed_vms = {
    ntp = {
      group       = "ntp"
      description = "NTP server (chrony): the time source of all the other virtual machines"
      flavor      = var.ntp_flavor
      volume_size = var.ntp_volume_size
    }
    central = {
      group       = "central"
      description = "Backend: API, Cassandra, Elasticsearch and dashboard"
      flavor      = var.central_flavor
      volume_size = var.central_volume_size
    }
    agent = {
      group       = "agents"
      description = "Honeypot agent"
      flavor      = var.agent_flavor
      volume_size = var.agent_volume_size
    }
    applications = {
      group       = "applications"
      description = "Vulnerable applications: DVWA and Juice Shop"
      flavor      = var.applications_flavor
      volume_size = var.applications_volume_size
    }
    monitoring = {
      group       = "monitoring"
      description = "Prometheus and Grafana"
      flavor      = var.monitoring_flavor
      volume_size = var.monitoring_volume_size
    }
    attacker = {
      group       = "attackers"
      description = "Attack traffic generator"
      flavor      = var.attacker_flavor
      volume_size = var.attacker_volume_size
    }
    legitimate-user = {
      group       = "legitimate_users"
      description = "Legitimate traffic generator"
      flavor      = var.legitimate_user_flavor
      volume_size = var.legitimate_user_volume_size
    }
  }

  # The virtual machines of the other solutions which are compared with the honeypot
  solution_vms = {
    for index, name in var.solutions : name => {
      group       = "solutions"
      description = "Solution used for comparison"
      flavor      = var.solution_flavor
      volume_size = var.solution_volume_size
    }
  }

  vms = merge(local.fixed_vms, local.solution_vms)

  # The order of the groups in the generated inventory
  inventory_groups = ["ntp", "central", "agents", "applications", "solutions", "monitoring", "attackers", "legitimate_users"]
}

# ---------------------------------------------------------------- network
resource "openstack_networking_network_v2" "private" {
  name           = var.network_name
  admin_state_up = true
  mtu            = var.network_mtu
}

resource "openstack_networking_subnet_v2" "private" {
  name            = var.subnet_router_name
  network_id      = openstack_networking_network_v2.private.id
  cidr            = var.subnet_cidr
  ip_version      = 4
  dns_nameservers = var.dns_nameservers
}

resource "openstack_networking_router_v2" "router" {
  name                = var.subnet_router_name
  admin_state_up      = true
  external_network_id = data.openstack_networking_network_v2.external.id
}

resource "openstack_networking_router_interface_v2" "router" {
  router_id = openstack_networking_router_v2.router.id
  subnet_id = openstack_networking_subnet_v2.private.id
}

# ---------------------------------------------------------------- key pair
resource "openstack_compute_keypair_v2" "key" {
  name       = "${var.name_prefix}-key"
  public_key = file(pathexpand(var.public_key_path))
}

# ---------------------------------------------------------------- ports
# The private address of every virtual machine is allocated by OpenStack (DHCP) from the subnet; it is
# read from the port and written in the Ansible inventory (private_ip)
resource "openstack_networking_port_v2" "vm" {
  for_each           = local.vms
  name               = "${var.name_prefix}-${each.key}"
  network_id         = openstack_networking_network_v2.private.id
  security_group_ids = [data.openstack_networking_secgroup_v2.default.id]

  fixed_ip {
    subnet_id = openstack_networking_subnet_v2.private.id
  }
}

# ---------------------------------------------------------------- virtual machines
resource "openstack_compute_instance_v2" "vm" {
  for_each    = local.vms
  name        = "${var.name_prefix}-${each.key}"
  flavor_name = each.value.flavor
  image_id    = var.boot_from_volume ? null : data.openstack_images_image_v2.image.id
  key_pair    = openstack_compute_keypair_v2.key.name

  metadata = {
    role = each.value.group
  }

  dynamic "block_device" {
    for_each = var.boot_from_volume ? [1] : []
    content {
      uuid                  = data.openstack_images_image_v2.image.id
      source_type           = "image"
      destination_type      = "volume"
      volume_size           = each.value.volume_size
      boot_index            = 0
      delete_on_termination = true
    }
  }

  network {
    port = openstack_networking_port_v2.vm[each.key].id
  }

  depends_on = [openstack_networking_router_interface_v2.router]
}

# ---------------------------------------------------------------- floating IPs
resource "openstack_networking_floatingip_v2" "vm" {
  for_each = local.vms
  pool     = var.external_network_name
}

resource "openstack_networking_floatingip_associate_v2" "vm" {
  for_each    = local.vms
  floating_ip = openstack_networking_floatingip_v2.vm[each.key].address
  port_id     = openstack_networking_port_v2.vm[each.key].id
  depends_on  = [openstack_compute_instance_v2.vm]
}

# ---------------------------------------------------------------- Ansible inventory
locals {
  addresses = {
    for name, vm in local.vms : name => {
      group       = vm.group
      description = vm.description
      public_ip   = openstack_networking_floatingip_v2.vm[name].address
      private_ip  = openstack_networking_port_v2.vm[name].all_fixed_ips[0]
    }
  }
}

resource "local_file" "inventory" {
  filename        = "${path.module}/../ansible/inventory.ini"
  file_permission = "0644"
  content = templatefile("${path.module}/inventory.tftpl", {
    ssh_user         = var.ssh_user
    subnet_cidr      = var.subnet_cidr
    network_mtu      = var.network_mtu
    private_key_path = pathexpand(var.private_key_path)
    groups = [
      for group in local.inventory_groups : {
        name  = group
        hosts = { for name, vm in local.addresses : name => vm if vm.group == group }
      }
    ]
    addresses = local.addresses
  })
}

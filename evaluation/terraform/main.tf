data "openstack_networking_network_v2" "external" {
  name = var.external_network_name
}

data "openstack_images_image_v2" "image" {
  name        = var.image_name
  most_recent = true
}

# ---------------------------------------------------------------- virtual machines of the setup
# Every virtual machine is described here once; the ports, the instances, the floating IPs, the
# Ansible inventory and the outputs are generated from this map.
#   group:           the Ansible inventory group
#   host:            the host number in the subnet (fixed private address = cidrhost(subnet_cidr, host))
#   security_groups: the security groups of the port, in addition to "lab" (all except central)
locals {
  fixed_vms = {
    central = {
      group           = "central"
      description     = "Backend: API, Cassandra, Elasticsearch and dashboard"
      flavor          = var.central_flavor
      volume_size     = var.central_volume_size
      host            = 10
      security_groups = [openstack_networking_secgroup_v2.central.id]
    }
    agent = {
      group           = "agents"
      description     = "Honeypot agent"
      flavor          = var.agent_flavor
      volume_size     = var.agent_volume_size
      host            = 20
      security_groups = [openstack_networking_secgroup_v2.lab.id, openstack_networking_secgroup_v2.agent.id]
    }
    applications = {
      group           = "applications"
      description     = "Vulnerable applications: DVWA and Juice Shop"
      flavor          = var.applications_flavor
      volume_size     = var.applications_volume_size
      host            = 30
      security_groups = [openstack_networking_secgroup_v2.lab.id]
    }
    monitoring = {
      group           = "monitoring"
      description     = "Prometheus and Grafana"
      flavor          = var.monitoring_flavor
      volume_size     = var.monitoring_volume_size
      host            = 40
      security_groups = [openstack_networking_secgroup_v2.lab.id, openstack_networking_secgroup_v2.monitoring.id]
    }
    attacker = {
      group           = "attackers"
      description     = "Attack traffic generator"
      flavor          = var.attacker_flavor
      volume_size     = var.attacker_volume_size
      host            = 50
      security_groups = [openstack_networking_secgroup_v2.lab.id]
    }
    legitimate-user = {
      group           = "legitimate_users"
      description     = "Legitimate traffic generator"
      flavor          = var.legitimate_user_flavor
      volume_size     = var.legitimate_user_volume_size
      host            = 60
      security_groups = [openstack_networking_secgroup_v2.lab.id]
    }
  }

  # The virtual machines of the other solutions which are compared with the honeypot (.101, .102, ...)
  solution_vms = {
    for index, name in var.solutions : name => {
      group           = "solutions"
      description     = "Solution used for comparison"
      flavor          = var.solution_flavor
      volume_size     = var.solution_volume_size
      host            = 101 + index
      security_groups = [openstack_networking_secgroup_v2.lab.id, openstack_networking_secgroup_v2.solution.id]
    }
  }

  vms = merge(local.fixed_vms, local.solution_vms)

  # The order of the groups in the generated inventory
  inventory_groups = ["central", "agents", "applications", "solutions", "monitoring", "attackers", "legitimate_users"]
}

# ---------------------------------------------------------------- network
resource "openstack_networking_network_v2" "private" {
  name           = "${var.name_prefix}-network"
  admin_state_up = true
}

resource "openstack_networking_subnet_v2" "private" {
  name            = "${var.name_prefix}-subnet"
  network_id      = openstack_networking_network_v2.private.id
  cidr            = var.subnet_cidr
  ip_version      = 4
  dns_nameservers = var.dns_nameservers

  # The addresses given by DHCP (router, DHCP server) are kept away from the fixed addresses of the
  # virtual machines (.10 - .110)
  allocation_pool {
    start = cidrhost(var.subnet_cidr, 200)
    end   = cidrhost(var.subnet_cidr, 250)
  }
}

resource "openstack_networking_router_v2" "router" {
  name                = "${var.name_prefix}-router"
  admin_state_up      = true
  external_network_id = data.openstack_networking_network_v2.external.id
}

resource "openstack_networking_router_interface_v2" "router" {
  router_id = openstack_networking_router_v2.router.id
  subnet_id = openstack_networking_subnet_v2.private.id
}

# ---------------------------------------------------------------- security groups
# central: SSH, dashboard and API for the administrators, API for the agent, everything for the
# monitoring virtual machine (exporters). The other lab machines (for example the attacker) cannot
# reach it, because the API endpoints used by the agents are not authenticated.
resource "openstack_networking_secgroup_v2" "central" {
  name        = "${var.name_prefix}-central"
  description = "Central virtual machine: SSH, dashboard and API for the administrators, API for the agent, metrics for the monitoring"
}

resource "openstack_networking_secgroup_rule_v2" "central_admin" {
  for_each = {
    for pair in setproduct(var.admin_cidrs, [22, 3000, 8081]) : "${pair[0]}-${pair[1]}" => pair
  }
  direction         = "ingress"
  ethertype         = "IPv4"
  protocol          = "tcp"
  port_range_min    = each.value[1]
  port_range_max    = each.value[1]
  remote_ip_prefix  = each.value[0]
  security_group_id = openstack_networking_secgroup_v2.central.id
}

# The agent sends the logs to the API through the private network
resource "openstack_networking_secgroup_rule_v2" "central_agent" {
  direction         = "ingress"
  ethertype         = "IPv4"
  protocol          = "tcp"
  port_range_min    = 8081
  port_range_max    = 8081
  remote_group_id   = openstack_networking_secgroup_v2.agent.id
  security_group_id = openstack_networking_secgroup_v2.central.id
}

# Prometheus scrapes the exporters of the central virtual machine
resource "openstack_networking_secgroup_rule_v2" "central_monitoring" {
  direction         = "ingress"
  ethertype         = "IPv4"
  remote_group_id   = openstack_networking_secgroup_v2.monitoring.id
  security_group_id = openstack_networking_secgroup_v2.central.id
}

# lab: every virtual machine except central. The members reach each other on all the ports
# (attacker and legitimate user -> agent, solutions and applications; agent and solutions ->
# applications; monitoring -> exporters) and the administrators reach them through SSH.
resource "openstack_networking_secgroup_v2" "lab" {
  name        = "${var.name_prefix}-lab"
  description = "Lab virtual machines: all the traffic between them, SSH for the administrators"
}

resource "openstack_networking_secgroup_rule_v2" "lab_internal" {
  direction         = "ingress"
  ethertype         = "IPv4"
  remote_group_id   = openstack_networking_secgroup_v2.lab.id
  security_group_id = openstack_networking_secgroup_v2.lab.id
}

resource "openstack_networking_secgroup_rule_v2" "lab_ssh" {
  for_each          = toset(var.admin_cidrs)
  direction         = "ingress"
  ethertype         = "IPv4"
  protocol          = "tcp"
  port_range_min    = 22
  port_range_max    = 22
  remote_ip_prefix  = each.value
  security_group_id = openstack_networking_secgroup_v2.lab.id
}

# agent: the honeypot ports are open to everyone
resource "openstack_networking_secgroup_v2" "agent" {
  name        = "${var.name_prefix}-agent"
  description = "Agent virtual machine: honeypot ports for everyone"
}

resource "openstack_networking_secgroup_rule_v2" "agent_honeypot" {
  for_each          = toset([for port in var.honeypot_ports : tostring(port)])
  direction         = "ingress"
  ethertype         = "IPv4"
  protocol          = "tcp"
  port_range_min    = tonumber(each.value)
  port_range_max    = tonumber(each.value)
  remote_ip_prefix  = "0.0.0.0/0"
  security_group_id = openstack_networking_secgroup_v2.agent.id
}

# solution: the public ports of the compared solutions
resource "openstack_networking_secgroup_v2" "solution" {
  name        = "${var.name_prefix}-solution"
  description = "Solution virtual machines: public ports for everyone"
}

resource "openstack_networking_secgroup_rule_v2" "solution_public" {
  for_each          = toset([for port in var.solution_public_ports : tostring(port)])
  direction         = "ingress"
  ethertype         = "IPv4"
  protocol          = "tcp"
  port_range_min    = tonumber(each.value)
  port_range_max    = tonumber(each.value)
  remote_ip_prefix  = "0.0.0.0/0"
  security_group_id = openstack_networking_secgroup_v2.solution.id
}

# monitoring: Grafana and Prometheus for the administrators
resource "openstack_networking_secgroup_v2" "monitoring" {
  name        = "${var.name_prefix}-monitoring"
  description = "Monitoring virtual machine: Grafana and Prometheus for the administrators"
}

resource "openstack_networking_secgroup_rule_v2" "monitoring_admin" {
  for_each = {
    for pair in setproduct(var.admin_cidrs, [var.grafana_port, var.prometheus_port]) : "${pair[0]}-${pair[1]}" => pair
  }
  direction         = "ingress"
  ethertype         = "IPv4"
  protocol          = "tcp"
  port_range_min    = each.value[1]
  port_range_max    = each.value[1]
  remote_ip_prefix  = each.value[0]
  security_group_id = openstack_networking_secgroup_v2.monitoring.id
}

# ---------------------------------------------------------------- key pair
resource "openstack_compute_keypair_v2" "key" {
  name       = "${var.name_prefix}-key"
  public_key = file(pathexpand(var.public_key_path))
}

# ---------------------------------------------------------------- ports (fixed private addresses)
resource "openstack_networking_port_v2" "vm" {
  for_each           = local.vms
  name               = "${var.name_prefix}-${each.key}"
  network_id         = openstack_networking_network_v2.private.id
  security_group_ids = each.value.security_groups

  fixed_ip {
    subnet_id  = openstack_networking_subnet_v2.private.id
    ip_address = cidrhost(var.subnet_cidr, each.value.host)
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

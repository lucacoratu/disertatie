output "central_public_ip" {
  description = "The floating IP of the central virtual machine"
  value       = local.addresses["central"].public_ip
}

output "dashboard_url" {
  description = "The URL of the dashboard"
  value       = "http://${local.addresses["central"].public_ip}:3000"
}

output "api_url" {
  description = "The URL of the API"
  value       = "http://${local.addresses["central"].public_ip}:8081/api/v1"
}

output "agent_url" {
  description = "The URL of the honeypot agent"
  value       = "http://${local.addresses["agent"].public_ip}"
}

output "grafana_url" {
  description = "The URL of Grafana"
  value       = "http://${local.addresses["monitoring"].public_ip}:${var.grafana_port}"
}

output "prometheus_url" {
  description = "The URL of Prometheus"
  value       = "http://${local.addresses["monitoring"].public_ip}:${var.prometheus_port}"
}

output "ntp_private_ip" {
  description = "The private address of the NTP server used by all the other virtual machines"
  value       = local.addresses["ntp"].private_ip
}

output "vms" {
  description = "All the virtual machines with their Ansible group, role and addresses"
  value       = local.addresses
}

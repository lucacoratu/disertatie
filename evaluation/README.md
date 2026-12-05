# Evaluation setup

This directory deploys the honeypot system on OpenStack for the real-world evaluation. All the virtual machines are in the same private network and subnet (`10.20.0.0/24`). Their private addresses are allocated by the DHCP server of OpenStack and every virtual machine has a floating IP. Terraform writes both in the Ansible inventory (`ansible_host` = floating IP, `private_ip` = private address); `terraform output vms` shows them.

| Virtual machine | Role |
|---|---|
| `ntp` | NTP server (chrony), the time source of all the other virtual machines |
| `central` | Backend: Cassandra, Elasticsearch, the API and the dashboard |
| `agent` | The honeypot agent |
| `applications` | The vulnerable applications: [DVWA](https://github.com/digininja/DVWA) and [OWASP Juice Shop](https://github.com/juice-shop/juice-shop) |
| `monitoring` | Prometheus and Grafana |
| `attacker` | Attack traffic |
| `legitimate-user` | Legitimate user traffic |
| `solution-1` ... `solution-4` | Other solutions compared with the honeypot |

```
                        attacker, legitimate-user (inside the network or through the floating IPs)
                                     │
Internet ──:80, :3000──► agent  [one agent per app] ┐
Internet ──:80────────► solution-1..4 [other solutions] ┴──► applications [DVWA, Juice Shop]

agent ──logs, alerts (private network, :8081)──► central
Administrators ──:3000, :8081──► central [dashboard] ──► [API] ──► [Cassandra, Elasticsearch]
Administrators ──:3000, :9090──► monitoring [Grafana, Prometheus] ──► exporters on all the VMs
```

- [`terraform/`](terraform) creates the network, the security groups, the virtual machines and the floating IPs, and writes the Ansible inventory.
- [`ansible/`](ansible) installs Docker on the virtual machines, copies the source code, builds the images and starts the containers with Docker Compose.

Every component runs in Docker. The images are built on the virtual machines from the Dockerfiles in `agent/`, `api/` and `dashboard/`.

## Requirements
- An OpenStack project with an external network for the floating IPs and an Ubuntu 22.04 or 24.04 image
- [Terraform](https://developer.hashicorp.com/terraform/install) 1.5 or newer (or OpenTofu)
- Ansible 2.15 or newer (`ansible-core`) with the collections in `ansible/requirements.yml`, and `rsync`
- An SSH key pair (the public key is uploaded to OpenStack)
- The OpenStack credentials, either in `~/.config/openstack/clouds.yaml` or as an OpenStack RC file (`source project-openrc.sh`)

Recommended flavors: 4 vCPUs and 8 GB RAM for `central` (Cassandra and Elasticsearch use 2 GB of heap each), 2 vCPUs and 4 GB RAM for the other virtual machines. The project needs quota for 11 instances, 11 floating IPs and (with `boot_from_volume`) about 350 GB of volumes.

## 1. Create the virtual machines
```bash
cd evaluation/terraform
cp terraform.tfvars.example terraform.tfvars   # set the cloud, the external network, the image and the flavors
terraform init
terraform apply
```

The main variables (see `variables.tf` for all of them):

| Variable | Default | Description |
|---|---|---|
| `cloud` | `""` | The cloud in `clouds.yaml`; empty to use the `OS_*` environment variables |
| `endpoint_type` | `public` | The endpoints of the service catalog (`public`, `internal` or `admin`). Terraform ignores `interface` in `clouds.yaml`, so set the same value here (`internal` on clouds whose public endpoints do not work) |
| `name_prefix` | `doctorat` | The prefix of the names of the virtual machines, their ports and the key pair (`<name_prefix>-central`, ...) |
| `external_network_name` | (required) | The external network used by the router and the floating IPs |
| `image_name` | `Ubuntu 24.04` | The image of the virtual machines |
| `ssh_user` | `ubuntu` | The user of the image |
| `network_name` | `adaptive_honeypot_testing_network` | The name of the private network |
| `subnet_router_name` | `adaptive_honeypot_testing` | The name of the private subnet and of the router |
| `ntp_flavor` | `m1.small` | The flavor of the NTP server |
| `central_flavor`, `agent_flavor`, `applications_flavor`, `solution_flavor`, `monitoring_flavor`, `attacker_flavor`, `legitimate_user_flavor` | `m1.large` for `central`, `m1.medium` for the others | The flavors of the virtual machines |
| `boot_from_volume` | `true` | Boot from volumes of `*_volume_size` GB (60 for `central`, 40 for `monitoring`, 20 for `legitimate-user`, 30 for the others); set to `false` on clouds without block storage |
| `solutions` | `solution-1` ... `solution-4` | The names of the solution virtual machines (one virtual machine for each name) |

Terraform creates a private network with a router, a key pair, the virtual machines with floating IPs, and the file `ansible/inventory.ini` with the groups `ntp`, `central`, `agents`, `applications`, `solutions`, `monitoring`, `attackers` and `legitimate_users`. No security group or rule is created: every virtual machine uses only the `default` security group of the project, whose ingress rules must allow all the traffic (any protocol, any source). All the services (SSH, the dashboard, the API, Grafana, Prometheus, the agents, the applications, NTP) are therefore reachable through the floating IPs from the Internet.

`terraform output` shows the addresses of all the virtual machines and the URLs of the dashboard, the API, the agent, Grafana and Prometheus.

## 2. Configure the virtual machines
```bash
cd evaluation/ansible
ansible-galaxy collection install -r requirements.yml
# change admin_password (and the other settings) in group_vars/all.yml
ansible-playbook site.yml
```

The playbook (`site.yml`) runs these roles:

| Role | Hosts | What it does |
|---|---|---|
| `ntp_server` | `ntp` | Installs chrony, synchronizes it with the public NTP servers (`ntp_upstream_pools`), serves the time to the subnet and waits until the clock is synchronized |
| `ntp_client` | all except `ntp` | Installs chrony with the NTP server as its only source, waits until the clock is synchronized and checks that the NTP server is the selected source |
| `common` | all | Installs Docker and the Compose plugin from the Docker repository |
| `exporters` | all | Starts the node exporter (`9100`) and cAdvisor (`9338`), scraped by Prometheus through the private network |
| `central` | `central` | Copies `api/` and `dashboard/`, writes the API configuration and the Compose file in `/opt/honeypot/central`, builds the images and starts Cassandra, a container which creates the keyspace, Elasticsearch, the API and the dashboard, then waits until the API and the dashboard answer |
| `applications` | `applications` | Starts DVWA (`8080`) and Juice Shop (`3000`) in `/opt/honeypot/applications` |
| `agent` | `agents` | Copies `agent/`, writes one configuration for every application in `/opt/honeypot/agent/config/<application>`, waits until the API and the applications are reachable through the private network, builds the agent image and starts one agent for every application (DVWA on `80`, Juice Shop on `3000`) |
| `monitoring` | `monitoring` | Starts Prometheus, the blackbox exporter and Grafana (with the Prometheus data source and the Node Exporter Full dashboard) in `/opt/honeypot/monitoring` |
| `galah` | the solution `galah_vm` | Downloads the source of [Galah](https://github.com/0x4D31/galah) `galah_version` (v1.1.1, checksum verified), builds its image and starts it in `/opt/honeypot/galah` with the `openai` provider pointed at vLLM (`galah_llm_server_url`, `galah_llm_model`). Serves `galah_ports` and writes the events in `/opt/honeypot/galah/logs/galah.json` |
| `vellmes` | the solution `vellmes_vm` | Downloads the source of [VelLMes](https://github.com/stratosphereips/VelLMes-AI-Deception-Framework) `vellmes_version` (v0.22.0, checksum verified), builds its image and starts its HTTP personality in `/opt/honeypot/vellmes`: socat listens on `vellmes_port` and starts one VelLMes session for every connection, using vLLM through `OPENAI_BASE_URL`. Logs in `/opt/honeypot/vellmes/logs`, conversation history in `/opt/honeypot/vellmes/work/historyHTTP.txt` |
| `beelzebub` | the solution `beelzebub_vm` | Downloads the source of [Beelzebub](https://github.com/beelzebub-labs/beelzebub) `beelzebub_version` (v3.10.0, checksum verified), builds its image, validates the configuration and starts an HTTP service on `beelzebub_port` in `/opt/honeypot/beelzebub`: every request is answered by the `LLMHoneypot` plugin (`openai` provider) through vLLM. Events (JSON) in `/opt/honeypot/beelzebub/logs/beelzebub.log` |
| `honeyai` | the solution `honeyai_vm` | Downloads the source of [HoneyAI](https://github.com/martidu4/honey-ai) `honeyai_version` (checksum verified), builds it with its own Dockerfile and starts it in `/opt/honeypot/honeyai` with only the HTTP protocol (container port 8081 published on `honeyai_port`). The configuration is the `config.example.yaml` of that version with the `openai` provider pointed at vLLM and the reporting to external platforms disabled. Events (JSON lines) in `/opt/honeypot/honeyai/logs/events.json` |
| `targets` | `solutions`, `attackers`, `legitimate_users` | Writes `/opt/honeypot/targets.env` with the private URLs of the agents, the applications and the solutions |
| `traffic` | `attackers`, `legitimate_users` | Installs the tools (`nmap`, `sqlmap`, `ab`, ...), a Python virtual environment with `requests` and `locust` in `/opt/honeypot/venv`, and copies `scripts/classification` (traffic scripts and payloads) in `/opt/honeypot/traffic` |

The solution virtual machines get Docker and the exporters; Galah is deployed on `galah_vm`, VelLMes on `vellmes_vm`, Beelzebub on `beelzebub_vm` and HoneyAI on `honeyai_vm`, the other compared solutions are deployed separately (add the URLs they serve to `extra_probe_targets` to measure their response time).

The central virtual machine is configured before the agents, because an agent registers to the API only when it starts. The UUID received by every agent is kept in its `agent.conf`, and the playbook keeps it when it runs again, so an agent is not registered twice. The dashboard shows one agent for every application.

Cassandra and Elasticsearch are only reachable from the containers of the central virtual machine (their data is kept in Docker volumes). The applications are published on the applications virtual machine (also reachable through its floating IP, because of the open `default` security group).

Prometheus scrapes:
- `node` and `cadvisor`: every virtual machine (labels `instance` and `role`)
- `http`: the agents, the applications and Galah (`target="galah"`), through the blackbox exporter (`probe_duration_seconds` gives the response time with and without the agent), plus `extra_probe_targets`

Grafana provisions the dashboards of `grafana_dashboards` (downloaded from grafana.com on the monitoring virtual machine, pinned revisions) in the folder _Evaluation_. By default this is _Node Exporter Full_ (1860, revision 46), which shows every virtual machine: choose the job `node` and the virtual machine in `Host` (`agent`, `solution-1`, ...). To add a dashboard, add its ID and revision to `grafana_dashboards` (for example _cAdvisor_ 14282 for the containers); dashboards which ask for import inputs (`__inputs`) must be imported by hand instead.

The settings in `group_vars/all.yml`:

| Variable | Default | Description |
|---|---|---|
| `admin_username`, `admin_password` | `admin`, `change-me` | The account of the dashboard. Change the password, for example with `ansible-vault encrypt_string` |
| `api_port`, `dashboard_port` | `8081`, `3000` | The ports of the API and the dashboard |
| `api_public_address` | floating IP of `central` | The address of the API used by the browser for the WebSocket connection of the dashboard |
| `cassandra_heap_size`, `elasticsearch_heap_size` | `2G`, `2g` | The memory of the databases |
| `agent_operation_mode` | `waf` | `testing`, `waf` or `adaptive` (`adaptive` needs `llm_api_url`) |
| `agent_use_ai_classifier`, `agent_classifier` | `true`, `svc` | The ML classifier (`svc`, `knn` or `random-forest`) |
| `agent_classifier_processes` | `0` | The size of the classifier pool of every agent (`0` = one process for each CPU) |
| `llm_api_url` | `""` | The URL of the LLM API (`llm/app.py`), which is not deployed by this playbook because it needs a GPU server with Ollama |
| `applications` | DVWA and Juice Shop | For every application: the image, the port in the container, the port on the applications virtual machine (`host_port`) and the port of its agent (`agent_port`) |
| `grafana_admin_user`, `grafana_admin_password` | `admin`, `change-me` | The account of Grafana |
| `grafana_port`, `prometheus_port` | `3000`, `9090` | Must match the Terraform variables |
| `prometheus_retention`, `prometheus_scrape_interval` | `30d`, `15s` | |
| `extra_probe_targets` | `[]` | More URLs probed by the blackbox exporter |
| `grafana_dashboards` | Node Exporter Full | The dashboards downloaded from grafana.com and provisioned in Grafana |
| `ntp_upstream_pools` | `pool.ntp.org`, `time.cloudflare.com` | The public NTP servers used by the NTP server |
| `ntp_server_orphan_stratum` | `10` | The NTP server keeps serving its own clock when the public servers cannot be reached (`0` to disable) |
| `ntp_client_minpoll`, `ntp_client_maxpoll` | `4`, `6` | The poll interval of the clients (16 - 64 s) |
| `ntp_timezone` | `Etc/UTC` | The time zone of all the virtual machines |
| `galah_vm` | `gallah` | The solution virtual machine of Galah (its name in the Terraform `solutions`) |
| `vllm_base_url` | `""` (required) | The OpenAI-compatible base URL of vLLM used by Galah, VelLMes, Beelzebub and HoneyAI, ending in `/v1` (for example `http://<vllm host>:8000/v1`) |
| `vllm_model` | `""` (required) | The model name served by vLLM (as listed by `GET /v1/models`) |
| `vllm_api_key` | `EMPTY` | Sent as the bearer token. Galah needs a value; vLLM without `--api-key` ignores it |
| `galah_llm_server_url`, `galah_llm_model`, `galah_llm_api_key` | the `vllm_*` values | Override them to use another LLM server for Galah |
| `galah_version`, `galah_source_checksum` | `v1.1.1`, its SHA-256 | The release built from source; change both together |
| `galah_ports`, `galah_cache_duration`, `galah_llm_temperature` | `[80]`, `24`, `1` | The HTTP ports, the response cache in hours (`0` disables it) and the sampling temperature |
| `vellmes_vm` | `vellmes` | The solution virtual machine of VelLMes (its name in the Terraform `solutions`) |
| `vellmes_version`, `vellmes_source_checksum` | `v0.22.0`, its SHA-256 | The release built from source (the latest tag, identical to `main`); change both together |
| `vellmes_port` | `80` | The TCP port of the HTTP personality |
| `vellmes_llm_temperature`, `vellmes_llm_max_tokens` | `""` | Override the values of the HTTP personality (0.0 and 4000) |
| `vellmes_llm_server_url`, `vellmes_llm_model`, `vellmes_llm_api_key` | the `vllm_*` values | Override them to use another LLM server for VelLMes |
| `beelzebub_vm` | `beelzebub` | The solution virtual machine of Beelzebub (its name in the Terraform `solutions`) |
| `beelzebub_version`, `beelzebub_source_checksum` | `v3.10.0`, its SHA-256 | The release built from source; change both together |
| `beelzebub_port`, `beelzebub_headers`, `beelzebub_description` | `80`, Apache headers | The HTTP port and the fixed status headers of every response (the body comes from the LLM) |
| `beelzebub_llm_prompt` | `""` | The system prompt; empty for the default HTTP prompt of Beelzebub |
| `beelzebub_llm_endpoint` | `<vllm_base_url>/chat/completions` | The URL posted to by the `openai` provider of Beelzebub (the full endpoint, not the base URL) |
| `honeyai_vm` | `honey-ai` | The solution virtual machine of HoneyAI (its name in the Terraform `solutions`) |
| `honeyai_version`, `honeyai_source_checksum` | commit `c0d506b` of `main` (2026-12-03), its SHA-256 | The source built; set `v1.1.0` and the checksum given in `group_vars/all.yml` for the only release (2026-06-12, without the HTTP limit of 5 LLM pages per IP) |
| `honeyai_port`, `honeyai_server_header` | `80`, `Apache/2.4.57 (Debian)` | The HTTP port and the `Server` header |
| `honeyai_llm_temperature`, `honeyai_llm_timeout_ms` | `0.9`, `60000` | The sampling temperature and the timeout of an LLM call |
| `attacker_apt_packages`, `legitimate_user_apt_packages`, `traffic_python_packages` | | The tools installed on the traffic generators |

The playbook can be run again after changing the code or the settings: it copies the code, rebuilds the images and recreates the containers. The vulnerable applications are recreated as well, so their state is reset. To configure only some virtual machines, use `--limit`, for example `ansible-playbook site.yml --limit agents`.

## 3. Use the setup
- Dashboard: `http://<central floating IP>:3000` (log in with `admin_username` and `admin_password`)
- Agents: `http://<agent floating IP>` for DVWA (the default login is `admin` / `password`, then press "Create / Reset Database") and `http://<agent floating IP>:3000` for Juice Shop
- Grafana: `http://<monitoring floating IP>:3000`, Prometheus: `http://<monitoring floating IP>:9090`
- Traffic generators: `ssh ubuntu@<attacker floating IP>`, then
  ```bash
  set -a; . /opt/honeypot/targets.env; set +a
  . /opt/honeypot/venv/bin/activate
  sqlmap -u "$AGENT_DVWA_URL/vulnerabilities/sqli/?id=1&Submit=Submit" ...
  ```

Useful commands on the virtual machines:
```bash
cd /opt/honeypot/central && sudo docker compose ps                       # state of the central services
cd /opt/honeypot/central && sudo docker compose logs -f api              # logs of the API
cd /opt/honeypot/agent && sudo docker compose logs -f agent-dvwa         # logs of the DVWA agent
cd /opt/honeypot/applications && sudo docker compose logs -f juiceshop   # logs of Juice Shop
cd /opt/honeypot/monitoring && sudo docker compose ps                    # state of Prometheus and Grafana
```

## 4. Remove the setup
```bash
cd evaluation/terraform
terraform destroy
```
This deletes the virtual machines with their volumes, so the collected logs are lost. Export them from the dashboard first.

## Notes
- HoneyAI limits every client IP (hard-coded): at most 30 HTTP requests per minute (then silently blocked), and at most 5 LLM-generated pages per 30 minutes (then static Apache error pages). Many paths (WordPress, phpinfo, common scanner probes, its static cache) never reach the LLM. It also replaces an LLM answer that reveals the honeypot (for example the word "honeyai") with a fake 500 page (`identity_leak_blocked` event). With a single attacker virtual machine most requests are therefore answered statically; take this into account when comparing it. It is not probed by Prometheus, because the probes would use the LLM budget of the monitoring virtual machine.
- Beelzebub answers every HTTP request with status 200, the headers of `beelzebub_headers` and a body generated by the LLM from `Method, RequestURI, Body` (the request headers are not sent to the LLM). There is no cache and no history: every request is an LLM call, so it is not probed by Prometheus either.
- VelLMes is an interactive program (stdin and stdout), not a server. Its HTTP personality emulates an HTTP server reached with telnet: it reads the request until an empty line, then prints the answer of the LLM and waits for the next request on the same connection (it does not close it). Clients get a complete answer only if the LLM writes a correct `Content-Length`. All the sessions share one conversation history (`work/historyHTTP.txt`), which VelLMes continues and restarts after about 15 000 tokens, so vLLM needs a context of at least about 20 000 tokens (`--max-model-len`). It is not probed by Prometheus, because every probe would be an LLM request added to the history.
- Time synchronization: the clocks are synchronized before anything else is deployed, and the containers use the clock of their virtual machine, so the timestamps of the logs (API, agents, applications) and of the metrics can be compared across the virtual machines. Check the state with `chronyc tracking` and `chronyc sources` on any virtual machine; Prometheus also gets the offset of every virtual machine from the node exporter (`node_timex_offset_seconds`, `node_timex_sync_status`).
- The agents use HTTP and the agent virtual machine runs one agent for every application, because an agent forwards to a single web server. For HTTPS, set `protocol` to `https` in `roles/agent/templates/agent.conf.j2` and mount a certificate and a key in the agent container (the `agent/ssl` directory is not included in the image).
- Elasticsearch stops accepting logs when its disk is more than 90% full, so keep enough free space on `central` for the duration of the deployment.
- The API endpoints used by the agents are not authenticated and, with the open `default` security group, are reachable by anyone (the attacker virtual machine included). Restrict the `default` security group if this matters for the evaluation.

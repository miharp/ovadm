# ovadm Implementation Plan

This document describes the planned functionality for ovadm, the OpenVox Administration Module. It is a living document — update it as decisions are made and research fills gaps.

Modeled after [puppetlabs-peadm](https://github.com/puppetlabs/puppetlabs-peadm), ovadm provides Bolt plans and tasks that automate the deployment, upgrade, and lifecycle management of OpenVox Server infrastructure.

---

## Supported Topologies

OpenVox Server does not support HA replicas (that is a Puppet Enterprise feature). ovadm supports two topologies:

### Standard

A single OpenVox Server node managing agents.

```text
[Agents] → [OpenVox Server]
```

### Large

A server plus one or more compilers to distribute compilation load across large agent populations.

```text
[Agents] --catalogs-→ [Load Balancer] → [Compiler Pool]
    |                                          ↓
    +--------certs----------→ [OpenVox Server (CA)]
```

---

## Plans

### Top-Level Plans

| Plan | Description | Priority |
|------|-------------|----------|
| `ovadm::install` | Install a new OpenVox Server deployment | P0 |
| `ovadm::upgrade` | Upgrade an existing deployment in-place | P0 |
| `ovadm::upgrade_check` | Report what a major upgrade will need, read-only | P1 |
| `ovadm::status` | Report health of a running deployment | P0 |
| `ovadm::add_compiler` | Add a node to the `compiler_hosts` pool | P1 |
| `ovadm::add_agent` | Install and enroll agent nodes from the workstation | P2 |
| `ovadm::backup` | Back up the server into one checked archive | P1 |
| `ovadm::restore` | Put an archive back on the server it came from, by scope | P1 |
| `ovadm::extend_ca` | Extend the CA certificate and distribute the new bundle | P1 |
| `ovadm::revoke` | Revoke certificates on the CA and install the CRL on the compilers | P1 |
| `ovadm::sync_crl` | Install the CA's CRL on compilers and other hosts | P1 |

### Subplans (internal)

The top-level plans should be thin orchestrators that call focused subplans. This mirrors peadm's structure and makes individual steps testable.

**Install subplans:**

| Plan | Description |
|------|-------------|
| `ovadm::subplans::precheck` | Validate targets, OS, packages for the platform, Java, ports, time sync, memory |
| `ovadm::subplans::install` | Install packages and start services on the server |
| `ovadm::subplans::configure` | Apply initial configuration (puppet.conf) |
| `ovadm::subplans::agent_install` | Install OpenVox server on `compiler_hosts` targets and configure puppet.conf |
| `ovadm::subplans::cert_setup` | Submit and sign CSRs; embed pp_role extension |
| `ovadm::subplans::agent_package` | Install `openvox-agent` on `agent_hosts` and write puppet.conf; carries on past a failed host |
| `ovadm::subplans::agent_enroll` | Submit and sign the agents' CSRs and apply their first catalog; carries on past a failed host |
| `ovadm::subplans::restore_pass` | One pass of `ovadm::restore`: the files of a scope, missing gems, the termini package when asked, the server up, r10k deploy, one agent run |

**Upgrade subplans:**

| Plan | Description |
|------|-------------|
| `ovadm::subplans::upgrade_server` | Upgrade the server |
| `ovadm::subplans::upgrade_compilers` | Upgrade compiler pool nodes |
| `ovadm::subplans::upgrade_repo` | Switch nodes moving to a new major version (or from Puppet Server) to its repository |

---

## Task Catalog

Tasks are the atomic operations that plans compose. The following are implemented, grouped by function:

### Platform & Preflight

| Task | Description | Notes |
|------|-------------|-------|
| `ovadm::precheck` | Validate OS, OpenVox Server packages for the platform, Java version, open ports, NTP sync, memory for the heap | Returns structured JSON |
| `ovadm::os_identification` | Detect OS family, version, arch | Used to select package repo |
| `ovadm::wait_until_service_ready` | Poll until `puppetserver` responds on :8140 | Avoids race conditions after start |

### Package & Repository Management

| Task | Description | Notes |
|------|-------------|-------|
| `ovadm::configure_repo` | Enable the appropriate OpenVox apt/yum repo | Supports `apt_base_url`/`yum_base_url` for internal mirrors; removes other majors' release packages |
| `ovadm::install_server` | Install `openvox-server` package | Triggers systemd service setup |
| `ovadm::install_agent` | Install `openvox-agent` package | For compilers |
| `ovadm::get_version` | Return installed OpenVox Server version, or Puppet Server's | Used in upgrade validation |
| `ovadm::select_java` | Make sure the installed server has a supported Java (sets the `java` alternative on 8; checks the launcher on 9) | Run after every upgrade install |

### Service Management

| Task | Description | Notes |
|------|-------------|-------|
| `ovadm::service_status` | Report status of `puppetserver` service | Returns structured JSON |
| `ovadm::service_start` | Start `puppetserver` | |
| `ovadm::service_stop` | Stop `puppetserver` | |
| `ovadm::service_restart` | Restart `puppetserver` | Used post-config-change |

### Certificate Authority

| Task | Description | Notes |
|------|-------------|-------|
| `ovadm::set_csr_attributes` | Set the `pp_role` extension in `csr_attributes.yaml`, keeping the rest of an existing file | Must run before first agent run or puppetserver start |
| `ovadm::ca_setup` | Create the CA with `puppetserver ca setup` (root + intermediate, 15 years) | Must run before first puppetserver start; skipped when `ca_crt.pem` exists |
| `ovadm::sign_csr` | Sign a pending CSR on the CA; `already_signed` when the CA holds a signed certificate and no request, a failure for a refused request or a revoked certificate | |
| `ovadm::configure_ca_renewal` | Set `allow-auto-renewal` / `auto-renewal-cert-ttl` in `ca.conf` | Run before first puppetserver start; opt-in via `ovadm::install` `enable_cert_auto_renewal` |
| `ovadm::ca_expiry` | Report when the CA certificates, the CRLs, the host's copy of the CA and its own certificate expire, and whether the CA can be extended on this host | Read-only, any host; `ovadm::status` and `ovadm::extend_ca` |
| `ovadm::ca_extend` | Re-sign the CA certificates and the CA's CRLs with a later expiry and nothing else changed | The CA host, puppetserver stopped; both CA layouts, expired or not; supports `--noop` |
| `ovadm::ca_bundle_install` | Install the extended bundle and CRLs on a host: `localcacert`, `hostcrl`, OpenVoxDB's copy | Refuses a bundle that is not the CA of the host's own certificate |
| `ovadm::server_cert_regen` | Replace the CA host's own certificate, keeping its subject alternative names | For a server certificate that expired with a self-generated CA |
| `ovadm::cert_revoke` | Revoke certificates with `puppetserver ca revoke`, or revoke and delete them with `puppetserver ca clean` | The CA host, puppetserver running; refuses the server's own certname; reports each certname |
| `ovadm::crl_install` | Install the CA's CRLs as a host's `hostcrl` | Any host; refuses a CRL the host's CA did not sign or that has run out, never replaces a newer one; nothing restarted |

### Configuration Management

| Task | Description | Notes |
|------|-------------|-------|
| `ovadm::configure_puppet_conf` | Write `puppet.conf` on a target | Supports `ca_server` for compiler configuration |
| `ovadm::configure_compiler_ssl` | Configure SSL directories for compiler-mode operation | Run after cert signing |

### Agent Operations

| Task | Description | Notes |
|------|-------------|-------|
| `ovadm::agent_runonce` | Run the agent once on a target | Used for CSR submission and initial catalog application |
| `ovadm::agent_disable` | Disable the agent with a message and wait for a run under way to finish | Reports `disabled_here`, so an agent the operator had disabled is not enabled afterwards; used by `ovadm::upgrade` |
| `ovadm::agent_enable` | Enable the agent again after `ovadm::agent_disable` | With `only_message`, leaves an agent disabled for another reason alone |

### Status & Introspection

| Task | Description | Notes |
|------|-------------|-------|
| `ovadm::infrastatus` | Return full deployment status as JSON | Summary view for operators |
| `ovadm::upgrade_check` | Report what a major upgrade will need on a host: platform packages, latest release, removed settings, a modified `auth.conf`, report storage, deprecation warnings, added gems; in the environments, module metadata, `Deferred` and Ruby patterns; of the agents in OpenVoxDB, the platforms; and on an agent, platform packages, the `server` setting, removed settings and added gems | Read-only; the checks are data keyed by the target major, 9 first; `scope` picks the host's checks, the code's, the fleet's or an agent's |
| `ovadm::topology` | Report the server's certname and CA, its compilers (`pp_role=openvox_compiler` certificates), and where OpenVoxDB and PostgreSQL are, from files and packages only | Status output; the `topology.json` that `ovadm::backup` stores in the archive |

### Backup

| Task | Description | Notes |
|------|-------------|-------|
| `ovadm::backup_create` | Write one archive of the selected items with a manifest, the topology and a checksum of every file | Self-contained bash with a default for every `PT_*` input, so a timer can run it; needs `topology.sh` beside it |
| `ovadm::backup_verify` | Unpack an archive, check every checksum and the manifest, and compare its certname and package versions with the host | Run by `ovadm::backup` after every backup; usable alone before a restore |
| `ovadm::backup_restore` | Check an archive against the host (checksums, certname, server version, a CA that signed nothing since the backup), stop the services, extract the items in scope with owners and modes, start the services; `dry_run` reports only | Run by `ovadm::restore`; never puts `*.rpmnew` and the like back |
| `ovadm::install_package` | Install one package at a given version with dnf or apt-get | `ovadm::restore` uses it for `openvoxdb-termini` on a rebuilt host |

---

## Implementation Phases

### Phase 1 — Foundation (do first)

Goal: enough scaffolding to run against a real target and get meaningful output.

- [x] `ovadm::precheck` task — validates OS family, Java, port 8140, NTP
- [x] `ovadm::os_identification` task
- [x] `ovadm::service_status` task — returns structured JSON
- [x] `ovadm::status` plan — calls precheck + service_status and returns a report
- [x] `ovadm::subplans::precheck` plan — wraps the task with clear failure messages
- [x] Bolt inventory example (`inventory.yaml.example`)
- [x] Basic spec tests for tasks (10 acceptance tests, all passing)

**Deliverable:** `bolt plan run ovadm::status server_host=<target>` returns a real health report.

### Phase 2 — Install (Standard topology)

Goal: fully automated install of OpenVox Server on a single node.

- [x] `ovadm::configure_repo` task (apt + yum/dnf)
- [x] `ovadm::install_server` task
- [x] `ovadm::wait_until_service_ready` task
- [x] `ovadm::configure_puppet_conf` task
- [x] `ovadm::subplans::install` plan
- [x] `ovadm::subplans::configure` plan
- [x] `ovadm::install` plan (top-level, standard topology only)

Scope notes:

- `java_check` task dropped — `ovadm::precheck` already validates Java, and apt/yum pulls it in as a dependency of `openvox-server`.
- `sign_csr` / `submit_csr` deferred to Phase 5 — not needed for a standard single-node install where the server is its own CA.

**Deliverable:** `bolt plan run ovadm::install server_host=<target>` installs and configures a working OpenVox Server.

### Phase 3 — Status & Introspection

Goal: enrich status reporting and provide a single-task status dump for monitoring.

- [x] `ovadm::get_version` task — returns installed `openvox-server` version or `not_installed`
- [x] `ovadm::infrastatus` task — concise JSON status: version, service state, port 8140
- [x] `ovadm::status` plan — extended to include version in the report

Scope notes:

- `get_config` / `write_config` / `ovadm::convert` dropped — OpenVox has no console, RBAC, or orchestrator to wire up, so "adopting" an existing server into ovadm is just `ovadm::status` against it. No config file adoption needed.

**Deliverable:** `bolt plan run ovadm::status server_host=<target>` reports version alongside precheck and service status. `bolt task run ovadm::infrastatus --targets <target>` gives a quick machine-readable snapshot.

### Phase 4 — Upgrade

Goal: in-place version upgrade with service continuity.

- [x] `ovadm::get_version` task (finalized in Phase 3)
- [x] `ovadm::service_stop` / `ovadm::service_start` / `ovadm::service_restart`
- [x] `ovadm::subplans::upgrade_server` plan
- [x] `ovadm::upgrade` plan (standard topology)
- [x] Major version upgrades, including from Puppet Server 7 ([#60](https://github.com/miharp/ovadm/issues/60))
- [x] `ovadm::agent_disable` / `ovadm::agent_enable` tasks; the agent is disabled on the server and compilers for the whole upgrade ([#114](https://github.com/miharp/ovadm/issues/114))

**Deliverable:** `bolt plan run ovadm::upgrade server_host=<target> ovox_version=8.x.x` upgrades cleanly.

### Phase 5 — Large Topology (Compiler Pool)

Goal: install and upgrade across `server_host` + `compiler_hosts` deployments.

- [x] `ovadm::install_agent` task
- [x] `ovadm::agent_runonce` task
- [x] `ovadm::sign_csr` task — handles already-signed certs gracefully (autosign-safe)
- [x] `ovadm::set_csr_attributes` task — embeds `pp_role` in the CSR via `csr_attributes.yaml`
- [x] `ovadm::configure_compiler_ssl` task — configures SSL for compiler-mode operation
- [x] `configure_puppet_conf` extended with `ca_server` parameter
- [x] `ovadm::subplans::agent_install` plan
- [x] `ovadm::subplans::cert_setup` plan — sets `pp_role: openvox_compiler`, submits CSR, signs, runs agent
- [x] `ovadm::add_compiler` plan
- [x] `ovadm::add_agent` plan — `subplans::agent_package` + `subplans::agent_enroll`, per-host failure tolerance
- [x] Extend `ovadm::install` for Large topology
- [x] `ovadm::subplans::upgrade_compilers`
- [x] Extend `ovadm::upgrade` for Large topology

### Phase 6 — Internal Mirror Support

Goal: support air-gapped or proxied package repositories.

- [x] `configure_repo` extended with optional `apt_base_url` / `yum_base_url` parameters
- [x] `apt_base_url` / `yum_base_url` threaded through `install`, `upgrade`, and `add_compiler` top-level plans

**Deliverable:** All plans accept optional mirror URL parameters; omitting them defaults to public VoxPupuli repos.

---

## Key Differences from peadm

These are the places where ovadm diverges from peadm by necessity:

### Installation method

peadm downloads and runs a PE installer tarball. OpenVox is installed via OS packages:

```bash
# apt
wget https://apt.voxpupuli.org/openvox8-release-ubuntu22.04.deb
dpkg -i openvox8-release-ubuntu22.04.deb
apt install openvox-server

# yum/dnf
rpm -Uvh https://yum.voxpupuli.org/openvox8-release-el-9.noarch.rpm
yum install openvox-server
```

The `ovadm::configure_repo` and `ovadm::install_server` tasks replace peadm's `download` + `pe_install` pattern entirely.

### Java dependency

OpenVox Server requires Java 17 or Java 21 to be available on the target before installation. This is a mandatory precheck step that has no equivalent in peadm.

### Service names

| Component | peadm | ovadm |
|-----------|-------|-------|
| Server process | `pe-puppetserver` | `puppetserver` |
| CA service | embedded in `pe-puppetserver` | embedded in `puppetserver` |
| Database | `pe-postgresql` | External PostgreSQL or bundled |

### No console, no orchestrator

PE has a web console, activity service, RBAC database, and orchestrator service. OpenVox has none of these. The configure subplan is significantly simpler: there is no PE Console node group classification to manage.

### No RBAC / token API

peadm generates RBAC tokens for API access. OpenVox uses standard SSL client certificate auth. The `rbac_token` and `validate_rbac_token` tasks are not needed.

### Configuration file paths

| File | peadm (PE) | ovadm (OpenVox) |
|------|-----------|-----------------|
| Main config | `/etc/puppetlabs/puppet/puppet.conf` | `/etc/puppetlabs/puppet/puppet.conf` |
| Server config dir | `/etc/puppetlabs/puppetserver/conf.d/` | `/etc/puppetlabs/puppetserver/conf.d/` |
| Auth rules | `/etc/puppetlabs/puppetserver/conf.d/auth.conf` | `/etc/puppetlabs/puppetserver/conf.d/auth.conf` |
| SSL dir | `/etc/puppetlabs/puppet/ssl/` | `/etc/puppetlabs/puppet/ssl/` |
| CA cert | `/etc/puppetlabs/puppetserver/ca/ca_crt.pem` | `/etc/puppetlabs/puppetserver/ca/ca_crt.pem` |

**Confirmed on OpenVox 8.13.0 / CentOS Stream 10.** OpenVox inherits the `/etc/puppetlabs/` layout from upstream Puppet — it does not install under `/etc/openvox/` (that directory contains only `openvox.yml`, the OpenVox-specific service config).

### Certificate role extensions

peadm uses a custom OID arc for node role classification. ovadm uses the standard Puppet registered `pp_role` OID via `csr_attributes.yaml`, written before the node's first agent run (or before puppetserver's first start on the primary). The signed cert carries `$trusted['extensions']['pp_role']` for classification in Puppet code without a node classifier.

| Node type | `pp_role` value |
|-----------|-----------------|
| OpenVox Server | `openvox_server` |
| Compiler | `openvox_compiler` |

### Code management

peadm has deep Code Manager / r10k integration. OpenVox uses standard Puppet code deployment (r10k or direct). ovadm should support r10k configuration optionally but not require it for a basic install.

---

## Open Questions

1. ~~**Exact config file paths**~~ — Confirmed on OpenVox 8.13.0 / CentOS Stream 10. OpenVox inherits the `/etc/puppetlabs/` layout from upstream Puppet: `puppet.conf` at `/etc/puppetlabs/puppet/puppet.conf`, conf.d at `/etc/puppetlabs/puppetserver/conf.d/`, SSL at `/etc/puppetlabs/puppet/ssl/`. The `/etc/openvox/` directory exists but contains only `openvox.yml` (OpenVox-specific service config).

2. ~~**Service name**~~ — Confirmed `puppetserver` via [install_from_packages](https://docs.openvoxproject.org/openvox-server/latest/install_from_packages.html)

3. ~~**PostgreSQL packaging**~~ — Confirmed: OpenVox does not bundle PostgreSQL. The operator provides it from OS packages (EL10 AppStream ships PostgreSQL 16). OpenVoxDB (`openvoxdb`, `openvoxdb-termini` packages) integrates with whatever PostgreSQL is present.

4. ~~**OpenVoxDB**~~ — Confirmed: package names are `openvoxdb` and `openvoxdb-termini`; service name is `puppetdb`. Requires PostgreSQL 14+ with the `pg_trgm` extension. Listens on HTTP port 8080 (localhost only, no auth) and HTTPS port 8081 (mutual TLS, requires client cert). Not required for a basic install. An `ovadm::add_openvoxdb` plan was prototyped and tested (PR #32) but closed — the PostgreSQL prerequisite has too many infrastructure-specific variables (cloud RDS, managed services, auth config) to own well in a Bolt plan, and most operators will manage OpenVoxDB via Puppet modules instead.

5. ~~**Certificate extensions / compiler roles**~~ — Confirmed: OpenVox supports `csr_attributes.yaml` and the standard Puppet `pp_role` registered OID identically to upstream Puppet. ovadm uses `ovadm::set_csr_attributes` to write `extension_requests: pp_role: openvox_compiler` on compiler nodes before their first agent run (and `openvox_server` on the primary before first puppetserver start); the signed cert then carries `$trusted['extensions']['pp_role']` for classification in Puppet code. (peadm uses a custom OID arc; ovadm prefers the standard registered extension.)

6. ~~**Supported OS matrix**~~ — Targeting modern LTS platforms only: Rocky Linux 9, Ubuntu 22.04, Ubuntu 24.04, Debian 12. OpenVox publishes packages for a much wider set (EL 8-10, Debian 11-13, Ubuntu 20.04-26.04, Amazon Linux, SLES, Fedora) and other platforms will likely work, but CI coverage is intentionally kept narrow to reduce build burden.

7. ~~**Minimum Bolt version**~~ — Confirmed: targeting OpenBolt >= 5.0.0 (current series is 5.x). `metadata.json` updated. The 3.17.0 floor inherited from peadm was discarded.

---

## Contributing

If you are picking up a task, please open an issue first so work is not duplicated. See [CONTRIBUTING.md](../CONTRIBUTING.md) for code style and PR guidance.

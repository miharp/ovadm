# Installing OpenVox Server with ovadm

## Prerequisites

- [OpenBolt](https://github.com/OpenVoxProject/openbolt) installed (`gem install openbolt`)
- An inventory file — copy `inventory.yaml.example` to `inventory.yaml` and fill in your target details
- A supported Linux target with network access to install packages
- TCP 8140 open to the server from agents and compilers, and to each compiler from its agents — ovadm does not manage the host firewall (see below)

See the [README](../README.md) for the full requirements list.

## Standard topology

A single OpenVox Server node managing agents directly.

```bash
bolt plan run ovadm::install server_host=ovox-server.example.com
```

The plan:

1. Runs prechecks (OS, packages for the platform, Java, port 8140, host firewall, NTP, memory for the heap)
2. Configures the OpenVox package repository
3. Installs `openvox-server`
4. Writes `puppet.conf`
5. Embeds `pp_role: openvox_server` in the server certificate
6. Creates the CA with `puppetserver ca setup`
7. Starts and enables `puppetserver`
8. Waits for the service to respond on port 8140

## Large topology

An OpenVox Server plus one or more compilers that distribute catalog compilation.

```bash
bolt plan run ovadm::install \
  server_host=ovox-server.example.com \
  compiler_hosts=ovox-compiler01.example.com,ovox-compiler02.example.com
```

Additional steps for each compiler:

1. Installs `openvox-server` on the compiler
2. Configures `puppet.conf` to point at the server as CA
3. Embeds `pp_role: openvox_compiler` in the compiler certificate
4. Runs `puppet agent` to submit and sign the CSR
5. Starts `puppetserver` on the compiler

## The CA

Before the server starts for the first time, ovadm runs `puppetserver ca setup`, the same command the Puppet Enterprise installer uses. That builds a root certificate and an intermediate signing certificate, both valid for 15 years, and issues the server's own certificate from the intermediate.

Starting the service without that step — the path ovadm took before this was added, and what upstream Puppet Server does on its own — produces a single self-signed CA certificate instead, with no root key and a lifetime of `ca_ttl`: five years by default, so the CA expires at the same moment as the first agent certificates it signed.

To see which layout a server has:

```bash
# 2 = root + intermediate, 1 = the older single self-signed CA
grep -c 'BEGIN CERTIFICATE' /etc/puppetlabs/puppetserver/ca/ca_crt.pem

# when the CA expires
openssl x509 -in /etc/puppetlabs/puppetserver/ca/ca_crt.pem -noout -enddate
```

ovadm never touches a CA that already exists: `ca setup` is skipped whenever `ca_crt.pem` is present, so reruns and upgrades leave the existing layout alone. Servers installed by an earlier ovadm keep their single self-signed CA — switching to the intermediate layout means regenerating the CA and reissuing every certificate in the fleet, so plan it against the five-year expiry rather than doing it in place on a whim.

## DNS alt names

If agents connect to the server via a load balancer hostname or alias, embed it in the server certificate at install time:

```bash
bolt plan run ovadm::install \
  server_host=ovox-server.example.com \
  dns_alt_names='["puppet","puppet.example.com","ovox-lb.example.com"]'
```

ovadm passes these to `puppetserver ca setup` as `--subject-alt-names` when it creates the CA, so they land on the server certificate that setup issues. They are also written to `puppet.conf`, so a later certificate regeneration picks them up.

> **Note:** adding alt names after install means regenerating the server certificate — deleting it and reissuing with `puppetserver ca generate`. The CA itself is unaffected.

## Certificate auto-renewal

By default the CA signs certificates with a 5-year lifetime (`ca_ttl`), and nothing renews them — expiry at the 5-year mark is a common operational surprise. Install time is the one moment auto-renewal can be enabled cheaply, since it only affects certificates signed *after* it is turned on and nothing has been signed yet:

```bash
bolt plan run ovadm::install \
  server_host=ovox-server.example.com \
  enable_cert_auto_renewal=true
```

This sets `allow-auto-renewal: true` in `ca.conf` before the first service start. Every certificate the CA signs (compilers and agents) then gets the short auto-renewal TTL — the packaged `ca.conf` ships `60d` — and agents renew transparently during regular check-ins. Pass `auto_renewal_cert_ttl` (e.g. `90d`) to override the TTL.

The default is `false`, matching upstream, because auto-renewal is a contract with operational requirements ovadm cannot guarantee:

- **Agents must run regularly.** Renewal happens during agent runs (within `hostcert_renewal_interval`, default 30 days, of expiry). ovadm does not enable the agent service or set up cron — if your nodes only run agents ad hoc, their certificates expire after the short TTL. Only enable this if your fleet has regular agent runs.
- **Compilers need a restart to serve a renewed certificate.** A compiler's puppetserver loads its certificate at startup; the agent renewing the file on disk is not enough. Arrange a puppetserver restart/reload after renewal (e.g. via Puppet code watching the cert file).
- **The primary server's own certificate is mostly unaffected.** It is issued by `puppetserver ca setup` alongside the CA, before the service starts and before `ca.conf` is read, and gets the same 15-year lifetime rather than the auto-renewal TTL. Auto-renewal effectively governs compilers and agents only.

## Version parameters

`openvox-server` and `openvox-agent` are versioned independently. The server package has a minimum agent version dependency, so the package manager installs a compatible agent automatically.

| Parameter | Controls | Example |
| --------- | -------- | ------- |
| `ovox_server_version` | `openvox-server` package pinned to an exact version; omit for latest | `9.3.0` |
| `ovox_version` | Selects the major package repo (`openvox8` vs `openvox9`); only needed when targeting a different major release line | `8.34.0` |

Both parameters are optional. With neither, the plan installs the latest OpenVox Server 9. When `ovox_version` is omitted, the major repo is derived from `ovox_server_version`. If both are set, they should target the same major line.

To pin a specific server version:

```bash
bolt plan run ovadm::install \
  server_host=ovox-server.example.com \
  ovox_server_version=9.3.0
```

To install OpenVox 8, pass a version from that line: `ovox_server_version=8.19.0` for that release, or `ovox_version=8.34.0` for the latest OpenVox Server 8. Debian 12 needs one of them, because no OpenVox Server 9 packages are built for it and the precheck stops the install there.

## Environment

`environment` sets the environment the nodes' agents ask for from their first
run on, as `environment` in the `[agent]` section of `puppet.conf`. Omitted,
the agents use the server's default, `production`.

```bash
bolt plan run ovadm::install server_host=ovox-server.example.com \
  compiler_hosts=ovox-compiler01.example.com \
  environment=openvox9
```

It matters where the first agent run applies the site's code to the server or
compiler. If the control-repo keeps this deployment's pins in an environment
other than `production` (an `openvox9` branch next to a `production` on 8,
say), a run from `production` applies the other environment's pins and moves
the packages ovadm just installed.

The environment has to exist on the server by the time the compilers' first
run asks for it, which happens inside the plan. The plans pass it to those runs
as `--environment`, so a run against an environment the server does not have
fails instead of succeeding against `production`, and the plan stops there,
naming each compiler whose run applied no catalog and before puppetserver is
started on any of them. Without the flag the agent would have succeeded
against `production`, and worse: it remembers the environment the server
assigned and keeps using `production` on every later run, whatever
`puppet.conf` says, until a run with `--environment` clears it. When the
environment is deployed by r10k on the server the plan is building, deploy it
between `ovadm::install` of the server and adding the compilers, or run the
Standard install first and `ovadm::add_compiler` after the deploy. A compiler
the plan stopped on keeps its signed certificate; once the environment is
there, `ovadm::add_compiler` for it finishes the job.

## FIPS mode

OpenVox publishes separate packages for Enterprise Linux hosts running in FIPS mode, under `redhatfips` instead of `el` on `yum.voxpupuli.org` (x86-64, EL 9 for OpenVox 8 and 9, EL 10 for OpenVox 9). Their bundled OpenSSL runs with its FIPS provider; the `el` builds' does not. `ovadm::configure_repo` installs the `redhatfips` release package when the kernel reports FIPS mode (`/proc/sys/crypto/fips_enabled`), so `ovadm::install`, `ovadm::add_compiler`, `ovadm::add_agent` and `ovadm::upgrade` need no extra parameter on such a host; `fips=true` or `fips=false` on the task overrides the detection. A version passed as a bare `8.17.0` resolves to the FIPS build; a full `8.17.0-1.el9` would not exist in that repository.

The `redhatfips` packages of OpenVox Server 9 and OpenVoxDB 9 run on Java 21 only, while their launcher prefers an installed Java 25, so the precheck fails on a FIPS host where the launcher would pick Java 25, and `ovadm::upgrade`'s Java step accepts only 21 there. OpenVox Server 8 runs on Java 17 or 21 in FIPS mode as elsewhere.

Moving a host from the `el` to the `redhatfips` builds in place (a host put into FIPS mode after its first install) has one trap: the `redhatfips` agent package writes `/opt/puppetlabs/puppet/ssl/openssl.cnf` from its post-install script without owning it, and rpm then removes the `el` package's copy of that path, so the agent runs without its FIPS provider and nothing warns. After such a move, put the file back the way the package does, `cp --preserve openssl-fips.cnf openssl.cnf` in that directory, and check that `/opt/puppetlabs/puppet/bin/ruby -ropenssl -e 'p OpenSSL.fips_mode'` prints `true`. The [openvox_agent](https://forge.puppet.com/modules/miharp/openvox_agent) module does this on agents it manages; ovadm does not do it for the server and compilers it installs, which are expected to start out on the right build.

## Internal package mirror

If your nodes cannot reach the public VoxPupuli repositories, point `apt_base_url` and/or `yum_base_url` at an internal mirror of `https://apt.voxpupuli.org` or `https://yum.voxpupuli.org`. The mirror needs the same layout as the public site, such as a full copy or a caching proxy of it: ovadm downloads the release package from it (`openvox8-release-ubuntu24.04.deb`, `openvox8-release-el-9.noarch.rpm`) and points the repository file the package installs at it. That file is `/etc/apt/sources.list.d/openvox8-release.list` or `/etc/yum.repos.d/openvox8-release.repo`, and it names the public site otherwise.

```bash
bolt plan run ovadm::install \
  server_host=ovox-server.example.com \
  apt_base_url=https://packages.example.com/vox-apt \
  yum_base_url=https://packages.example.com/vox-yum
```

Both parameters are optional and default to the public repos. Pass them to `ovadm::add_compiler` as well if compilers are on an air-gapped network, and to `ovadm::upgrade` when it moves nodes to a new major version. On EL, reinstalling the release package rewrites its `.repo` file, so a node set up again without the parameter points back at the public site. On Debian and Ubuntu, ovadm keeps a `.list` file that was edited on the node.

## Installing from a direct package URL

To install a specific package artifact without configuring a repository — useful for pre-release builds or testing — pass `package_url` with a direct link to an RPM or deb:

```bash
bolt plan run ovadm::install \
  server_host=ovox-server.example.com \
  package_url=https://s3.example.com/openvox-server-9.0.0-....el9.noarch.rpm
```

When `package_url` is set, the package repo is still configured for dependency resolution (the server package's dependencies, like `openvox-agent`, are pulled from the repo). The server package itself is installed from the provided URL. `ovox_server_version` and the mirror URL parameters are ignored. The repo is OpenVox 9's unless `ovox_version` says otherwise, so pass `ovox_version` with a URL to an OpenVox 8 package.

## Using a parameter file

For repeatable runs or complex topologies, use a JSON parameter file instead of CLI arguments. The `examples/` directory contains starter files for each topology.

Copy and edit the relevant file:

```bash
cp examples/install-large.json my-install.json
# edit my-install.json with your hostnames
bolt plan run ovadm::install --params @my-install.json
```

Example contents of `examples/install-large.json`:

```json
{
  "server_host": "ovox-server.example.com",
  "compiler_hosts": "ovox-compiler01.example.com,ovox-compiler02.example.com",
  "dns_alt_names": ["puppet", "puppet.example.com", "ovox-lb.example.com"]
}
```

`dns_alt_names` is optional. Add `apt_base_url` or `yum_base_url` only if you need an internal package mirror.

## Verifying the install

```bash
bolt plan run ovadm::status server_host=ovox-server.example.com
```

Or for a quick machine-readable snapshot:

```bash
bolt task run ovadm::infrastatus --targets ovox-server.example.com
```

`ovadm::install` checks readiness against `https://localhost:8140`, so it
succeeds on a host whose firewall still blocks 8140 from everywhere else. The
precheck prints a `WARNING ... firewall:` line when firewalld or ufw is active
without a rule for 8140 (it reads firewalld's default zone only, and does not
inspect raw nftables or iptables rules), but it never stops the install. If
agents or compilers cannot connect after a clean install, open the port:

```bash
# firewalld (RHEL family)
firewall-cmd --permanent --add-port=8140/tcp && firewall-cmd --reload

# ufw (Ubuntu, Debian)
ufw allow 8140/tcp
```

Then confirm from another machine:

```bash
curl -sk https://ovox-server.example.com:8140/status/v1/simple   # running
```

SELinux needs nothing extra: the install runs clean with SELinux enforcing
(checked on AlmaLinux 10, no AVC denials).

## Sizing the server

ovadm leaves OpenVox Server's packaged settings in place: at most 4 JRuby
instances and a 2 GB heap, however many CPUs and how much memory the host
has. On a larger host, catalog requests then wait for a JRuby while most of
the CPU sits idle. In a
[benchmark](https://github.com/miharp/puppet-openvox_tune/blob/main/benchmark/results/2026-10-06-hetzner-cpx62.md)
on a 16-vCPU server, the settings recommended for it compiled about three
times as many catalogs a minute as the packaged ones: 300 against 105, with
environment caching on in both.

[miharp-openvox_tune](https://forge.puppet.com/modules/miharp/openvox_tune)
recommends settings for each host from its CPUs and memory. Add it to your
Bolt project beside ovadm:

```ruby
mod 'miharp-openvox_tune', '0.1.0'
```

and run its plan after the install. In a Large topology, run it against the
server and the compilers together: the compilers compile the catalogs, so
the server gets only a few JRuby instances.

```bash
bolt plan run openvox_tune::tune \
  --targets ovox-server.example.com,ovox-compiler01.example.com,ovox-compiler02.example.com \
  hiera=openvox_tune
```

The plan changes nothing on the hosts. It prints each host's settings as
Hiera data, with compilers built alike sharing one block. To apply them,
commit that data and assign the module's `openvox_tune` class to the server
and the compilers. The class restarts puppetserver after a change, and more
JRuby instances take a while to warm up, so apply new settings at a quiet
time. See the module's
[README](https://github.com/miharp/puppet-openvox_tune#applying-the-settings)
for details.

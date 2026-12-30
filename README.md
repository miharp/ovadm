# ovadm - OpenVox Administration Module

[![CI](https://github.com/miharp/ovadm/actions/workflows/ci.yml/badge.svg)](https://github.com/miharp/ovadm/actions/workflows/ci.yml)
[![Install test](https://github.com/miharp/ovadm/actions/workflows/install-test.yml/badge.svg)](https://github.com/miharp/ovadm/actions/workflows/install-test.yml)
[![OpenVox compatible](https://img.shields.io/badge/OpenVox-8%20%7C%209-orange.svg)](https://voxpupuli.org/openvox/)
[![OpenBolt](https://img.shields.io/badge/OpenBolt-5-orange.svg)](https://github.com/OpenVoxProject/openbolt)
[![Release](https://img.shields.io/github/v/release/miharp/ovadm)](https://github.com/miharp/ovadm/releases/latest)
[![Puppet Forge](https://img.shields.io/puppetforge/v/miharp/ovadm)](https://forge.puppet.com/modules/miharp/ovadm)
[![Puppet Forge downloads](https://img.shields.io/puppetforge/dt/miharp/ovadm)](https://forge.puppet.com/modules/miharp/ovadm)
[![License](https://img.shields.io/github/license/miharp/ovadm)](https://github.com/miharp/ovadm/blob/main/LICENSE)

ovadm is an [OpenBolt](https://github.com/OpenVoxProject/openbolt) module for deploying, upgrading, and managing [OpenVox Server](https://docs.openvoxproject.org) infrastructure. It is modeled after [puppetlabs-peadm](https://github.com/puppetlabs/puppetlabs-peadm) and adapted for OpenVox's package-based install and simpler architecture (no console, orchestrator, or RBAC database).

> **Experimental.** This module works against real targets but has not been validated at scale.

## Requirements

- [OpenBolt](https://github.com/OpenVoxProject/openbolt) >= 5.0.0 (gem: `gem install openbolt`)
- Ruby >= 3.2 (for the test suite - use rbenv or equivalent, not the system Ruby)
- A supported Linux target: Rocky Linux 9, Ubuntu 22.04, Ubuntu 24.04, Debian 12 (tested in CI); AlmaLinux 9 and 10 (tested by hand on cloud VMs). Debian 12 has OpenVox Server 8 packages only, so give an OpenVox 8 version there
- Java 17 or 21 for OpenVox Server 8, or 21 or 25 for OpenVox Server 9, on the target - installed automatically as a dependency of `openvox-server`
- At least 2,253 MB of memory on the server and each compiler: OpenVox Server refuses to start on less than 1.1 times its heap, which is 2 GB as packaged. The precheck fails below that

## Plans

| Plan | Description |
| ---- | ----------- |
| `ovadm::install` | Install OpenVox Server (Standard or Large topology) |
| `ovadm::upgrade` | Upgrade an existing deployment in-place |
| `ovadm::upgrade_check` | Report what a major upgrade will need, without changing anything: the settings, files and gems on the server, the code in its environments and the platforms of its agents, that the upgrade guide tells you to review |
| `ovadm::status` | Report health and topology: prechecks, service state, installed version, compilers, where OpenVoxDB and PostgreSQL are, when the CA and the server certificate expire, and whether each host's CRL is the CA's |
| `ovadm::add_compiler` | Add a compiler node to an existing deployment |
| `ovadm::add_agent` | Install and enroll agent nodes from the workstation |
| `ovadm::backup` | Back up the CA, certificates, configuration and the deployed code record into one checked archive on the server |
| `ovadm::restore` | Put an archive back on the server it came from: all of it, or the CA, the configuration or the code |
| `ovadm::extend_ca` | Extend the CA certificate, before or after it expires, and put the new bundle on the server, the compilers and the hosts you name |
| `ovadm::revoke` | Revoke certificates on the CA and give every compiler the new CRL, so the hosts are refused everywhere when the plan ends |
| `ovadm::sync_crl` | Bring the CRL on the compilers, or on any host whose copy has run out, up to date with the CA's |

## Installing

Pin a release in your `Puppetfile`, from the [Forge](https://forge.puppet.com/modules/miharp/ovadm):

```ruby
mod 'miharp-ovadm', '0.18.0'
```

or straight from git, which is the same code under the same version:

```ruby
mod 'miharp-ovadm',
  git: 'https://github.com/miharp/ovadm',
  tag: 'v0.18.0'
```

Releases are listed on the [releases page](https://github.com/miharp/ovadm/releases), with notes in [CHANGELOG.md](https://github.com/miharp/ovadm/blob/main/CHANGELOG.md). Running from a clone works too — every plan below is run with `--modulepath` pointed at the checkout's parent, or from inside a Bolt project that has it on the modulepath.

## Quick start

```bash
bolt plan run ovadm::install server_host=ovox-server.example.com
```

That installs the latest OpenVox Server 9. For OpenVox 8, add a version, such as `ovox_server_version=8.19.0`.

Copy `inventory.yaml.example` to `inventory.yaml` and fill in your target details before running any plan.

## Documentation

- [Installing](https://github.com/miharp/ovadm/blob/main/documentation/install.md) - Standard, Large, DNS alt names, certificate auto-renewal, internal mirrors
- [Upgrading](https://github.com/miharp/ovadm/blob/main/documentation/upgrade.md) - Minor/patch and major version upgrades
- [Checking before a major upgrade](https://github.com/miharp/ovadm/blob/main/documentation/upgrade_check.md) - What `ovadm::upgrade_check` looks at, how to read its report, and what it does not check
- [Managing compilers](https://github.com/miharp/ovadm/blob/main/documentation/add_compiler.md) - Adding and removing compiler nodes
- [Adding agents](https://github.com/miharp/ovadm/blob/main/documentation/add_agent.md) - Enrolling stock hosts as agents, pointed at the server, a compiler or a load balancer
- [Backup and restore](https://github.com/miharp/ovadm/blob/main/documentation/backup_restore.md) - What a primary server holds, in three tiers, `ovadm::backup` and `ovadm::restore`, and the same by hand
- [Extending the CA](https://github.com/miharp/ovadm/blob/main/documentation/extend_ca.md) - When the CA certificate expires, `ovadm::extend_ca` before and after that day, and who gets the new bundle
- [Revoking certificates and the CRL](https://github.com/miharp/ovadm/blob/main/documentation/crl.md) - Why a revocation does not reach the compilers by itself, `ovadm::revoke` and `ovadm::sync_crl`, and when a CRL runs out
- [Reference](https://github.com/miharp/ovadm/blob/main/REFERENCE.md) - Every plan and task with its parameters, generated from the code
- [Architecture](https://github.com/miharp/ovadm/blob/main/documentation/architecture.md) - Topologies, plan structure, cert extensions, peadm comparison
- [Docker testing](https://github.com/miharp/ovadm/blob/main/documentation/docker_testing.md) - Local three-node dev environment
- [Implementation roadmap](https://github.com/miharp/ovadm/blob/main/documentation/plan.md) - Task catalog and design decisions

## Related modules

ovadm installs, upgrades, adds compilers and enrolls agents from a
workstation, and then leaves the hosts in the state the OpenVox packages
define: at most 4 JRuby instances and a 2 GB heap, whatever the host's size,
no agent runs scheduled, and nothing enforced afterwards. It does not care what takes over: theforeman-puppet, your own
profiles, or these modules from the same family, which pick up where it
leaves off:

- [miharp-openvox_server](https://forge.puppet.com/modules/miharp/openvox_server)
  manages a server or compiler from a Puppet run: package, CA, settings,
  TLS termination and service. With the same inputs, its first run after
  `ovadm::install` changes nothing. Upgrades across a server and its
  compilers stay with `ovadm::upgrade`, which orders the CA server before
  its compilers, as a Puppet run on one host cannot.
- [miharp-openvox_tune](https://forge.puppet.com/modules/miharp/openvox_tune)
  sizes the server and compilers for their CPUs and memory. An OpenBolt plan
  recommends the settings, and a class applies them from Hiera. See
  [Sizing the server](https://github.com/miharp/ovadm/blob/main/documentation/install.md#sizing-the-server).
- [miharp-openvox_agent](https://forge.puppet.com/modules/miharp/openvox_agent)
  upgrades `openvox-agent` on agents from a Puppet run, including from
  Puppet 7 and between OpenVox major versions. `ovadm::add_agent` enrolls a
  host once; its upgrades afterwards are this module's.
- [voxpupuli/puppet-openvox_bootstrap](https://github.com/voxpupuli/puppet-openvox_bootstrap)
  installs the agent package on more platforms than ovadm, Windows among
  them, with tasks that run on the node. It does not enroll the node with the
  CA; `ovadm::add_agent` does, on the platforms ovadm tests.

## Contributing

See [CONTRIBUTING.md](https://github.com/miharp/ovadm/blob/main/CONTRIBUTING.md) for code style, testing, and PR guidance.

## Status

This project is experimental. It may move under the [OpenVox project](https://openvoxproject.org) organization if it gains community support.

## License

Apache-2.0 - see [LICENSE](https://github.com/miharp/ovadm/blob/main/LICENSE).

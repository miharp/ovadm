# Checking before a major upgrade

`ovadm::upgrade` moves a server to a new major version, and its precheck
confirms that the host can run it: Java, memory, the port, the clock. Neither
looks at your own settings and files, and for an upgrade from OpenVox 8 to 9
that is where the work is. `ovadm::upgrade_check` reads them and reports what
the [upgrade guide](https://docs.openvoxproject.org/openvox/9.x/upgrade_major.html)
tells you to review.

The plan changes nothing. It installs nothing, writes no file and restarts no
service, so you can run it weeks ahead of the upgrade and again after each
fix.

## Running it

```bash
bolt plan run ovadm::upgrade_check server_host=ovox-server.example.com
```

On a Large topology, name the compilers as you do for `ovadm::upgrade`. Each
has its own `puppet.conf`, `auth.conf` and gems:

```bash
bolt plan run ovadm::upgrade_check \
  server_host=ovox-server.example.com \
  compiler_hosts='["compiler01.example.com","compiler02.example.com"]'
```

The plan checks an upgrade to the major after the one installed. `ovox_major`
names it instead. ovadm has checks for 9.

## Reading the report

```text
ovadm 0.16.1
=== ovox-server.example.com: openvox-server 8.12.1-1+ubuntu24.04 to OpenVox 9 ===
  ✓ server_packages: OpenVox Server 9 packages are built for Ubuntu 24.04.5 LTS.
  ! latest_release: Not on the latest 8.x release (apt data as of the last apt-get update). Upgrade to it first: what 9 removes may only log a deprecation warning there.
      openvox-server 8.12.1-1+ubuntu24.04 is installed, 8.13.0-1+ubuntu24.04 is available
      See https://docs.openvoxproject.org/openvox/9.x/upgrade_major.html#before-you-upgrade
  ! removed_settings: /etc/puppetlabs/puppet/puppet.conf sets 1 setting that OpenVox 9 removes, and then ignores without a message.
      pluginsync in [main], line 3
      See https://docs.openvoxproject.org/openvox/9.x/upgrade_major.html#removed-settings
  ! auth_conf: /etc/puppetlabs/puppetserver/conf.d/auth.conf differs from the packaged file. The upgrade keeps it, with its OpenVox Server 8 rules, and puts the new file beside it as auth.conf.dpkg-dist. Carry the rule changes over after the upgrade, or in the module that manages the file.
      See https://docs.openvoxproject.org/openvox/9.x/upgrade_major.html#server-and-openvoxdb-changes
  ✓ report_storage: reports = puppetdb is set in /etc/puppetlabs/puppet/puppet.conf and keeps its value.
  ! deprecation_warnings: Deprecation warnings in /var/log/puppetlabs/puppetserver/puppetserver.log: 2 lines, 1 distinct message. Resolve them before the upgrade.
      2x Puppet The function 'hiera' is deprecated in favor of using 'lookup'.
      See https://docs.openvoxproject.org/openvox/9.x/upgrade_major.html#before-you-upgrade
  ! agent_gems: 1 gem added to the agent's Ruby. The Ruby in OpenVox 9 looks in another directory, so each has to be reinstalled after the upgrade. A gem that the puppet_gem provider manages comes back with the first agent run.
      r10k-5.0.2
      See https://docs.openvoxproject.org/openvox/9.x/upgrade_major.html#reinstall-gems-added-to-the-agents-ruby
  ✓ server_gems: No gems installed with puppetserver gem.
  5 to review, 3 passed
```

| Mark | Meaning |
| --- | --- |
| `✓` | Nothing to do. |
| `!` | Something to review or change. What was found is listed below it, with the section of the guide that explains it. |
| `✗` | The upgrade cannot go ahead as things are. |
| `-` | The check could not be made, and the line says why. |

A failed check does not fail the plan: it returns the same results it prints,
under `upgrade_check`, for a script to read. Each node has a `status`, which
is the worst of its checks (a skipped check counts as a warning), and each
check has a `status`, a `detail`, the `items` found and a `guide` link.

## What it checks

| Check | What it reads | Result |
| --- | --- | --- |
| `server_packages` | `/etc/os-release` | Fails on a platform with no OpenVox Server packages for the new major, such as Debian 12 for 9. Warns on a platform ovadm does not know. |
| `latest_release` | What `apt-cache policy` or `dnf check-update` says about `openvox-agent`, `openvox-server`, `openvoxdb` and `openvoxdb-termini` | Warns when a newer release of the current major is available. Most of what a major removes is deprecated, with a warning, during the one before, so the latest release is the one that warns. |
| `removed_settings` | `puppet.conf` | Warns for each setting the new major removes. For 9: `configprint`, `pluginsync`, `data_binding_terminus`, `environment_data_provider`. The new version ignores them without a message. |
| `auth_conf` | `dpkg -V` or `rpm -V` for the server package | Warns when `auth.conf` differs from the packaged file. The upgrade then keeps your copy with its old rules and puts the new file beside it. |
| `report_storage` | `reports` in `puppet.conf`, and the report directory | Warns when `reports` is not set and nodes have had reports stored in the last 7 days. The default in 9 is `none`, so the server stops writing them. |
| `deprecation_warnings` | `/var/log/puppetlabs/puppetserver/puppetserver.log` | Warns when the log mentions a deprecation, and lists up to 20 distinct messages, the most frequent first. |
| `agent_gems` | Gem specifications under `/opt/puppetlabs/puppet/lib/ruby/gems/` that the agent package does not own | Lists the gems to reinstall after the upgrade. The new Ruby looks in a new directory. |
| `server_gems` | Gem specifications under `/opt/puppetlabs/server/data/puppetserver/jruby-gems/` | Lists the gems installed with `puppetserver gem`. They carry over; check that each supports the new Ruby level. |

Three of them have limits worth knowing:

- **`latest_release`** uses what the package manager knows. On apt that is
  the state of the last `apt-get update`. On dnf, `check-update` may refresh
  the repository metadata in dnf's own cache, which is the one thing the plan
  can cause to be written. If the repository is already the new major's, the
  check is skipped.
- **`report_storage`** goes by the modification time of each node's
  directory under `reportdir`, not by reading the reports.
- **`deprecation_warnings`** reads the current log only, so it covers the
  time since the last rotation. Agents log their own deprecation warnings,
  and those are not in it.

## What it does not check

A report with no warnings is not a promise that the upgrade is safe. The plan
reads the server; the guide lists more:

- **Your code.** Modules whose `metadata.json` excludes the new major,
  `Deferred` values, and Ruby in custom facts, functions, types and providers
  that the new Ruby or OpenFact no longer runs.
- **Your agents.** Agents on platforms with no packages for the new major,
  and agents that relied on the default server name `puppet`, which 9
  removes.

Both are planned ([#130](https://github.com/miharp/ovadm/issues/130)). Until then, the
[upgrade guide](https://docs.openvoxproject.org/openvox/9.x/upgrade_major.html)
is the list to work through, and [Upgrading](upgrade.md) describes what
`ovadm::upgrade` does when you are ready.

# Checking before a major upgrade

`ovadm::upgrade` moves a server to a new major version, and its precheck
confirms that the host can run it: packages for the platform, Java, memory,
the port, the clock. Neither looks at your own settings, files and code, and
for an upgrade from OpenVox 8 to 9 that is where the work is.
`ovadm::upgrade_check` reads them and reports what the
[upgrade guide](https://docs.openvoxproject.org/openvox/9.x/upgrade_major.html)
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

The code in the server's environments is scanned as well: every manifest and
every Ruby file of every module. The compilers serve a copy of that code, so
it is read on the server only. `skip_code_scan=true` leaves the scan out.

### The agents

Where the server sends data to OpenVoxDB, the plan asks OpenVoxDB for the
operating system of every node and lists those on a platform with no packages
for the new major. It asks as the server does: the URL is `server_urls` in
`puppetdb.conf`, or `https://puppetdb:8081` where none is set, and the
certificate is the server's own.

A server sends data to OpenVoxDB when it has a `puppetdb.conf`, when
`reports` or `storeconfigs_backend` in `puppet.conf` names `puppetdb`, or when
`routes.yaml` gives the server a `puppetdb` terminus. A server with none of
these gets a line that says so, for information.

To look at agents themselves, name them:

```bash
bolt plan run ovadm::upgrade_check \
  server_host=ovox-server.example.com \
  agent_hosts='["web01.example.com","web02.example.com"]'
```

Each gets a report of its own. These are Linux nodes that Bolt can reach; one
it cannot reach is reported and the plan carries on. A server or compiler
runs an agent too, so name it in `agent_hosts` as well to have its agent
checked.

## Reading the report

```text
ovadm 0.16.1
=== ovox-server.example.com: openvox-server 8.19.0-1+ubuntu24.04 to OpenVox 9 ===
  ✓ server_packages: OpenVox Server 9 packages are built for Ubuntu 24.04.5 LTS.
  ✓ latest_release: The repositories offer nothing newer than openvox-server 8.19.0-1+ubuntu24.04 (apt data as of the last apt-get update).
  ! removed_settings: /etc/puppetlabs/puppet/puppet.conf sets 1 setting that OpenVox 9 removes, and then ignores without a message.
      pluginsync in [main], line 15
      See https://docs.openvoxproject.org/openvox/9.x/upgrade_major.html#removed-settings
  ✓ auth_conf: /etc/puppetlabs/puppetserver/conf.d/auth.conf is the packaged file, so the upgrade replaces it with the OpenVox Server 9 rules.
  ✓ report_storage: reports is not set, and nothing was written to /opt/puppetlabs/server/data/puppetserver/reports in the last 7 days.
  ✓ deprecation_warnings: /var/log/puppetlabs/puppetserver/puppetserver.log mentions no deprecation. It covers the time since the log was last rotated.
  ✓ agent_gems: No gems added to the agent's Ruby.
  ✓ server_gems: No gems installed with puppetserver gem.
  ! module_metadata: The metadata.json of 1 module in 1 environment under /etc/puppetlabs/code/environments does not admit OpenVox 9. Nothing enforces that when a catalog is compiled; it says the release was not tested on 9. Look for a newer release of each.
      puppet-nginx 8.4.0: openvox >= 8.19.0 < 9.0.0 (production)
      See https://docs.openvoxproject.org/openvox/9.x/upgrade_major.html#test-then-upgrade
  ! deferred_functions: Deferred is used in 1 place. OpenVox 9 agents resolve deferred functions before the run starts, so one that needs something the same run installs fails. Check each, or set preprocess_deferred = false on the agents.
      modules/stdlib/functions/deferrable_epp.pp:10 (production)
      See https://docs.openvoxproject.org/openvox/9.x/upgrade_major.html#deferred-functions-are-preprocessed-again-by-default
  ! ruby_code: 2 lines in the modules' Ruby code that the Ruby in OpenVox 9 treats differently. The scan knows a few patterns only; run the modules' unit tests as well.
      modules/archive/lib/puppet/functions/archive/assemble_nexus_url.rb:3: requires cgi, which no longer comes with the agent (production)
      modules/stdlib/lib/puppet/parser/functions/base64.rb:38: requires base64, which no longer comes with the agent (production)
      See https://docs.openvoxproject.org/openvox/9.x/upgrade_major.html#review-ruby-code-for-ruby-40
  i fact_code: None of the known patterns in 169 Ruby files. That is not a test: the scan knows a few patterns for what the OpenFact in OpenVox 9 treats differently. Run the modules' unit tests.
  ! agent_platforms: 4 agents of the 8 in OpenVoxDB are on a platform with no OpenVox 9 packages. Each needs a new platform before its agent can be upgraded.
      Amazon 2: 1 agent (aws01.example.com)
      CentOS 7: 2 agents (web01.example.com, web02.example.com)
      Debian 11: 1 agent (db01.example.com)
      See https://docs.openvoxproject.org/openvox/9.x/upgrade_major.html#before-you-upgrade
  5 to review, 7 passed, 1 for information
=== app01.example.com: openvox-agent 8.34.0-1+ubuntu24.04 to OpenVox 9 ===
  ✓ agent_packages: OpenVox 9 agent packages are built for Ubuntu 24.04.5 LTS.
  ✗ server_setting: /etc/puppetlabs/puppet/puppet.conf sets neither server nor server_list, and SRV records are not in use, so this agent contacts the OpenVox 8 default, a host named puppet. OpenVox 9 has no default, and the agent fails. Set it before the upgrade: puppet config set server <NAME> --section main
      See https://docs.openvoxproject.org/openvox/9.x/upgrade_major.html#agents-no-longer-default-to-a-server-named-puppet
  ✓ removed_settings: /etc/puppetlabs/puppet/puppet.conf sets nothing that OpenVox 9 removes.
  ✓ agent_gems: No gems added to the agent's Ruby.
  1 failed, 3 passed
```

| Mark | Meaning |
| --- | --- |
| `✓` | Nothing to do. |
| `!` | Something to review or change. What was found is listed below it, with the section of the guide that explains it. |
| `✗` | The upgrade cannot go ahead as things are. |
| `-` | The check could not be made, and the line says why. |
| `i` | For information, and not a result. A scan of the Ruby code found none of its patterns, which is not a pass, or the server has no OpenVoxDB to ask about its agents. |

A failed check does not fail the plan: it returns the same results it prints,
for a script to read, under `upgrade_check` for each server's own checks,
`code_check` for the code, `fleet_check` for the agents in OpenVoxDB and
`agent_check` for each of `agent_hosts`. Each result has a `status`, which
is the worst of its checks (a skipped check counts as a warning, and
information does not count), and each check has a `status`, a `detail`, the
`items` found and a `guide` link.

## What it checks

On the server and on each compiler:

| Check | What it reads | Result |
| --- | --- | --- |
| `server_packages` | `/etc/os-release` | Fails on a platform with no OpenVox Server packages for the new major, such as Debian 12 for 9. Warns on a platform ovadm does not know. |
| `latest_release` | What `apt-cache policy` or `dnf check-update` says about `openvox-agent`, `openvox-server`, `openvoxdb` and `openvoxdb-termini` | Warns when a newer release of the current major is available. Most of what a major removes is deprecated, with a warning, during the one before, so the latest release is the one that warns. |
| `removed_settings` | `puppet.conf` | Warns for each setting the new major removes. For 9: `configprint`, `pluginsync`, `data_binding_terminus`, `environment_data_provider`. The new version ignores them without a message. |
| `auth_conf` | `dpkg -V` or `rpm -V` for the server package | Warns when `auth.conf` differs from the packaged file. The upgrade then keeps your copy with its old rules and puts the new file beside it. |
| `report_storage` | `reports` in `puppet.conf`, and the server\x27s report directory: `reports` under `server-var-dir` of `puppetserver.conf`, or `reportdir` where `puppet.conf` sets it | Warns when `reports` is not set and nodes have had reports stored in the last 7 days. The default in 9 is `none`, so the server stops writing them. |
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

In the code on the server, which is every environment under
`environmentpath`, the directories of its `modulepath`, and the
`basemodulepath`:

| Check | What it reads | Result |
| --- | --- | --- |
| `module_metadata` | The `requirements` in each module's `metadata.json`: the `openvox` entry, or the `puppet` entry where there is none | Lists the modules whose requirement does not admit the new major, such as `< 9.0.0`. Nothing enforces the requirement at compile time; it says the release was not tested there. |
| `deferred_functions` | Each environment's main manifest (`manifest` in `environment.conf`, or `default_manifest`) and the manifests of its modules | Lists each use of `Deferred`, with file and line. Agents on 9 resolve deferred functions before the run starts, where 8 resolved them as it went. |
| `ruby_code` | Every `.rb` file under a module's `lib` | Lists the lines that match a known Ruby 4.0 problem: `open` with a pipe, a `require` of `base64`, `multi_json` or the full `cgi`, and a `Net::HTTP` request with a body in a file that sets no `Content-Type`. |
| `fact_code` | The same files | Lists the lines that match a known OpenFact 6 problem: the deprecated `exec` and `which` calls, the `time_limit` and `limit` options, and the `ldapname` option. |

A finding that is in several environments is listed once, with the names of
the first three. A check lists at most 100 findings.

The two Ruby checks are a search for patterns, not a test:

- A line that matches is worth a look, and may be fine. A function that
  requires `base64` and only ever runs on the server is one example.
- Code that matches nothing may still break. For that reason a scan that
  finds nothing is reported as information (`i`), not as passed. Run the
  modules' unit tests on the new Ruby to know.

Of the agents, from OpenVoxDB, asked on the server:

| Check | What it reads | Result |
| --- | --- | --- |
| `agent_platforms` | The `os` fact of every active node in OpenVoxDB | Lists the agents on a platform with no packages for the new major, by platform, with the names of the first three. For 9: Enterprise Linux 7, Amazon Linux 2, Fedora 42, Debian 11 and Ubuntu 25.04. Skipped when OpenVoxDB does not answer, and for information only when the server sends nothing to OpenVoxDB. |

It goes by the facts each node last sent, and a node that OpenVoxDB has
expired or deactivated is not in the list.

On each node of `agent_hosts`:

| Check | What it reads | Result |
| --- | --- | --- |
| `agent_packages` | `/etc/os-release` | Fails on a platform with no agent packages for the new major. Warns on a platform ovadm does not know. |
| `server_setting` | `[main]` and `[agent]` of `puppet.conf` | Fails when neither `server` nor `server_list` is set and `use_srv_records` is not `true`. Such an agent contacts the host named `puppet`, a default that 9 removes, and its runs fail after the upgrade. |
| `removed_settings` | `puppet.conf` | As on a server. |
| `agent_gems` | Gem specifications that the agent package does not own | As on a server. |

`server_setting` reads the file. It does not see a server named on the
command line, such as `puppet agent --server` in a cron job or a unit file.

## What it does not check

A report with no warnings is not a promise that the upgrade is safe. The plan
reads the nodes it is given; the guide lists more. Agents that are not in
`agent_hosts` are checked for their platform only, and `agent_hosts` takes
Linux nodes. A script that names a removed setting, such as
`puppet agent --configprint`, is not found either.

The [upgrade guide](https://docs.openvoxproject.org/openvox/9.x/upgrade_major.html)
is the list to work through, and [Upgrading](upgrade.md) describes what
`ovadm::upgrade` does when you are ready.

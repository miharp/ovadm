# Upgrading OpenVox Server with ovadm

## Before anything changes: the backup

The plan takes a backup of the server before it touches a package:
`ovadm::backup` with its defaults, so the CA, the certificates, the
configuration and the record of the deployed code, verified, under
`/var/backups/openvox`. The archive's path is printed:

```text
Pre-upgrade backup of ovox-server.example.com: /var/backups/openvox/openvox-backup-ovox-server.example.com-20261022T120000Z.tar.gz. Copy it off the host; it is the way back if this upgrade goes wrong.
```

`backup_destination` moves it, `backup_extra_paths` adds paths outside
`/etc/puppetlabs/` (the r10k deploy key, say), and `skip_backup=true` skips
it. Compilers hold nothing unique and are not backed up. What the archive
holds, and how to use it when the upgrade goes wrong, is on the
[backup and restore](backup_restore.md#an-upgrade-gone-wrong) page.

## The agent during the upgrade

After the prechecks and before the backup, the plan disables the Puppet agent
on the server and on every compiler in `compiler_hosts`, with
`puppet agent --disable` and a message that names the upgrade. It waits up to
five minutes for a run already under way to finish, and enables the agents
again when the last compiler is ready. A scheduled run, from the `puppet`
service or from cron, therefore cannot land on a server in the middle of the
upgrade, and someone who runs the agent by hand there is told why not:

```text
Notice: Skipping run of Puppet configuration client; administratively disabled (Reason: 'ovadm upgrade to 8.13.0 in progress');
Use 'puppet agent --enable' to re-enable.
```

- **An agent that was already disabled** is left as it is and stays disabled
  afterwards. The plan names the host and the message it was disabled with.
- **If the upgrade fails**, the agents the plan disabled are enabled again
  before it stops with the error.
- **If the plan itself is interrupted** (the connection is lost, or you stop
  Bolt), the agents stay disabled with that message. Run the plan again: it
  recognises its own message and enables them at the end. Or run
  `puppet agent --enable` on each host.
- **A run still under way after five minutes** stops the plan before anything
  is upgraded.

Only the servers the plan upgrades are touched; the agents on your other
nodes keep running.

### When your Puppet code pins the version

The first agent run after the upgrade applies your site's code to the
upgraded servers. Code that pins `openvox-server` to a version, or its
package repository to a major version, undoes the upgrade if the pin still
names the old one. The
[openvox_server](https://forge.puppet.com/modules/miharp/openvox_server)
module pins when it is given `package_version` or `collection`, and a pinned
version there is allowed to downgrade.

So change the pin first, and run the plan straight afterwards:

1. Set the new version or collection in your control repository and deploy
   it.
2. Run `ovadm::upgrade` for the same version.

Between the two steps a scheduled run can move a server on its own. The plan
waits for it, then finds that server already on the target version. Within a
major version that is harmless. Before a move to a new major version, where
the server has to go first, close the gap by disabling the agents yourself
before step 1 and enabling them after step 2; the plan leaves an agent you
disabled alone:

```bash
bolt command run "puppet agent --disable 'moving to OpenVox 9'" \
  --targets ovox-server.example.com,ovox-compiler01.example.com
# deploy the new pin, run ovadm::upgrade, then:
bolt command run 'puppet agent --enable' \
  --targets ovox-server.example.com,ovox-compiler01.example.com
```

Without a pin there is nothing to change. openvox_server with no
`package_version` keeps the version that is installed, and with no
`collection` it stays on the collection the host is on.

## Standard topology

```bash
bolt plan run ovadm::upgrade \
  server_host=ovox-server.example.com \
  ovox_server_version=8.13.0
```

The plan installs the target version, makes sure the default Java is one the new version supports, restarts the service, waits for readiness, and reports the installed version. The `openvox-agent` package is managed by the server package's dependency — the package manager will satisfy it automatically.

The same command upgrades to a new major version, or from Puppet Server to OpenVox; see [Major version upgrades](#major-version-upgrades).

## Edited configuration files

Configuration files you have edited are kept. When the new package ships a different version of one, it is written beside yours for you to compare: `.dpkg-dist` on Debian and Ubuntu (for example `/etc/default/puppetserver.dpkg-dist`), `.rpmnew` on EL. Files you have not edited are replaced by the new version.

## Large topology

```bash
bolt plan run ovadm::upgrade \
  server_host=ovox-server.example.com \
  compiler_hosts=ovox-compiler01.example.com,ovox-compiler02.example.com \
  ovox_server_version=8.13.0
```

The server is upgraded first, then the compilers. The agent is disabled on all of them from the start, as [above](#the-agent-during-the-upgrade).

By default the compilers are upgraded all at once: each step runs on every compiler together, so they all restart in the same minute and nothing in the pool compiles until they are back. That is the quickest way through, and it suits a maintenance window or a pool the main server can stand in for.

### One compiler at a time

Add `rolling=true` to keep the pool compiling during the upgrade:

```bash
bolt plan run ovadm::upgrade \
  server_host=ovox-server.example.com \
  compiler_hosts=ovox-compiler01.example.com,ovox-compiler02.example.com \
  ovox_server_version=8.13.0 \
  rolling=true
```

The plan then takes the compilers in the order you list them. Each one is upgraded, restarted and answering again before the next is touched, and the plan prints a line as it starts each:

```text
Upgrading compiler ovox-compiler01.example.com (1 of 2).
Upgrading compiler ovox-compiler02.example.com (2 of 2).
```

What to expect:

- **It takes longer.** The time for one compiler, a minute or two, is spent once per compiler.
- **One compiler is out at a time.** The others need the capacity to carry its share. A load balancer with a health check stops sending agents to the compiler that is restarting. Without one, an agent run that reaches it fails, and the agent's next run succeeds.
- **The pool runs two versions until the last compiler is done.** That is already true between the server and the compilers in any upgrade, and it is fine within a major version. For a move to a new major version, upgrading all at once keeps that period shortest.
- **A failure stops the plan there.** The compilers after the failed one are not touched and keep compiling on the version they had. The plan prints what the failed compiler reported, then which compilers were upgraded and which were not:

  ```text
  Compiler ovox-compiler02.example.com failed: The task failed with exit code 1 and no stdout, but stderr contained:
  Job for puppetserver.service failed because the control process exited with error code.
  The plan stops here. Upgraded before it: ovox-compiler01.example.com. Not touched, and still on the version they had: ovox-compiler03.example.com.
  ```

  Fix the failed compiler and run the plan again with the same parameters. A host already on the target version has nothing to install, but the plan takes a new backup and restarts each service again, one compiler at a time.

## Internal package mirror

Within a major version, no flag is needed: the plan installs from the repository configured at install time, so nodes pointed at an internal mirror keep using it.

A node moving to a new major version gets that version's release package, which is downloaded from `https://apt.voxpupuli.org` or `https://yum.voxpupuli.org` unless you pass `apt_base_url` or `yum_base_url` with the same values you gave `ovadm::install`. With them, the new repository file points at the mirror too.

## Upgrading from a direct package URL

To upgrade using a specific package artifact without a repo — useful for pre-release builds — pass `package_url` instead of `ovox_server_version`:

```bash
bolt plan run ovadm::upgrade \
  server_host=ovox-server.example.com \
  package_url=https://s3.example.com/openvox-server-9.0.0-....el9.noarch.rpm
```

`ovox_server_version` is optional when `package_url` is provided. The plan will fail if neither is given.

## Using a parameter file

```bash
cp examples/upgrade.json my-upgrade.json
# set ovox_server_version and your hostnames
bolt plan run ovadm::upgrade --params @my-upgrade.json
```

Example contents of `examples/upgrade.json`:

```json
{
  "server_host": "ovox-server.example.com",
  "ovox_server_version": "8.13.0"
}
```

Add `compiler_hosts` as needed.

## Major version upgrades

Upgrading to a new major version is the same command with a version from the new line. The plan works out the target major version from `ovox_server_version`:

```bash
# OpenVox 8 to 9
bolt plan run ovadm::upgrade server_host=ovox-server.example.com ovox_server_version=9.0.0

# Puppet Server 7 to OpenVox 8
bolt plan run ovadm::upgrade server_host=puppet7.example.com ovox_server_version=8.16.0
```

Upgrade one major version at a time. A Puppet Server 7 host goes straight to OpenVox 8; OpenVox 7 is not needed in between. A Puppet Server 8 host moves to OpenVox 8 the same way.

Before an upgrade to OpenVox 9, run [`ovadm::upgrade_check`](upgrade_check.md). It reports what the new major version needs of your settings, code and agents, and changes nothing, so it can run weeks ahead. `ovadm::upgrade` prints a line that names it and does not run it.

The precheck runs on the server and on every compiler in `compiler_hosts`. It stops the plan, before anything is changed, when one of them is on a platform that the new major version has no OpenVox Server packages for, such as Debian 12 for 9.

For each node on an older major version, or still running Puppet Server, the plan does what the upstream upgrade guides describe by hand:

1. **Switches the package repository.** It installs the new major's release package (`openvox9-release`, say) and removes the release packages of other OpenVox and Puppet major versions. On Debian and Ubuntu the old one has to go first, since each ships the same apt preferences file. Nodes already on the target major keep their repository, so re-running the plan after a failure is safe.
2. **Installs the new package.** `openvox-server` replaces `puppetserver`, and the agent package on the node moves to the matching `openvox-agent`. The CA, certificates, `puppet.conf`, `conf.d`, and gems installed with `puppetserver gem` carry over. Replacing `puppetserver` makes the package's install hook reset the `[server]` paths in `puppet.conf` (`vardir`, `logdir`, `rundir`, `pidfile`, `codedir`); the plan puts your `puppet.conf` back afterwards.
3. **Makes sure the server has a supported Java.** OpenVox Server 8 runs `/usr/bin/java`, and its package pulls in a JRE but leaves the `java` alternative alone, so a Puppet Server 7 host still on Java 8 or 11 would fail at startup with `UnsupportedClassVersionError`. When the default Java is not 17 or 21, the plan points the `java` alternative at the newest of those installed. Precheck reports the old Java as a warning rather than a failure for this reason.
   OpenVox Server 9 packages (from 9.0.0-rc2) pick their own Java through a launcher, `/opt/puppetlabs/server/apps/puppetserver/bin/java`, that the service and the `puppetserver` CLI both run: the first of Java 25 and 21 installed, or `JAVA_BIN` from the defaults file when it names one of those. The `java` alternative doesn't reach the server there, so the plan leaves it alone and checks what the launcher runs instead. The launcher uses a `JAVA_BIN` as it is, whatever its version, so the plan stops before the restart if `JAVA_BIN` names a Java older than 21. Precheck follows the same rule: on a host that already has OpenVox Server 9 it checks the Java the launcher runs, and before an upgrade to 9 it does not check the system `java` at all.
4. **Restarts and waits for readiness**, as for any upgrade.

To upgrade to a new major version from a `package_url` alone, pass `ovox_major` as well, since there is no version to take it from.

### Order and what ovadm leaves to you

The plan upgrades the server, then the compilers. Upgrade agents only after that: an OpenVox 8 agent cannot use a Puppet 7 server, and fails with `Error 406 on SERVER: Not Acceptable` when the server falls back to PSON for a catalog. Older agents keep working against the upgraded server while you roll the new version out.

ovadm does not manage OpenVoxDB. Upgrade `openvoxdb` and `openvoxdb-termini` by hand, in the same maintenance window as the server, so the two do not run different major versions for longer than the upgrade takes.

Read the upstream guide for the upgrade first. Most of what changes between major versions is in the language, agents, and settings, which ovadm does not touch:

- [Upgrading from Puppet 7 to OpenVox 8](https://github.com/OpenVoxProject/openvox-docs/pull/498) (openvox-docs#498, in review)
- [Upgrading from OpenVox 8 to OpenVox 9](https://github.com/OpenVoxProject/openvox-docs/pull/461) (openvox-docs#461, in review)

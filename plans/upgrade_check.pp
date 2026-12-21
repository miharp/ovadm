# @summary Report what a major upgrade will need, without changing anything
#
# Looks at what `ovadm::upgrade` and its precheck do not: the settings, files
# and gems on the server, the code in its environments and the platforms of
# its agents, that the upgrade guide tells you to review before moving to the
# next major version. Each check is reported as passed (✓), a warning (!), a
# failure (✗), skipped (-, it could not be made) or for information (i, a
# note and not a result), and every warning and failure names the section of
# the guide that explains it. Nothing is installed, written or restarted, so
# the plan can run weeks ahead of the upgrade and as often as you like.
#
# A report with no warnings is not a promise that the upgrade is safe. The
# plan checks what can be read from the nodes it is given; the guide lists
# the rest.
#
# @param server_host
#   The OpenVox Server node. Its environments are the code that is scanned,
#   and where it sends data to OpenVoxDB, it asks OpenVoxDB for the platform
#   of every agent.
#
# @param compiler_hosts
#   Compiler pool nodes to check as well (Large topology). Each has its own
#   puppet.conf, auth.conf and gems. Their copy of the code is not scanned.
#
# @param agent_hosts
#   Agent nodes to check as well: whether agent packages exist for the
#   platform, whether anything tells the agent which server to contact, the
#   removed settings and the gems added to its Ruby. Linux nodes only. A node
#   that cannot be reached is reported and does not stop the plan.
#
# @param ovox_major
#   The OpenVox major version to check an upgrade to. Defaults to the major
#   after the one installed on each node. ovadm has checks for 9.
#
# @param skip_code_scan
#   Do not scan the environments on the server: module metadata, `Deferred`
#   and the Ruby patterns. The scan reads every manifest and Ruby file of
#   every environment, which takes a while where there are many.
#
# @return
#   `ovadm_version`, the version of ovadm doing the reporting;
#   `upgrade_check`, the raw results of the `ovadm::upgrade_check` task for
#   each server's own checks; `code_check`, the same for the code on the
#   server, or `undef` with `skip_code_scan`; `fleet_check`, the same for
#   the agents in OpenVoxDB; and `agent_check`, the same for each of
#   `agent_hosts`, or `undef` without them. Each result has a `status`
#   (`pass`, `warn`, `fail` or `not_installed`), the installed version, the
#   major checked and the `checks`, each with a `status`, a `detail`, the
#   `items` found and a `guide` link.
#
plan ovadm::upgrade_check(
  TargetSpec           $server_host,
  Optional[TargetSpec] $compiler_hosts = undef,
  Optional[TargetSpec] $agent_hosts    = undef,
  Optional[Integer[9]] $ovox_major     = undef,
  Boolean              $skip_code_scan = false,
) {
  $ovadm_version = ovadm::version()

  $targets = $compiler_hosts ? {
    undef   => get_targets($server_host),
    default => get_targets($server_host) + get_targets($compiler_hosts),
  }

  $params = $ovox_major ? {
    undef   => {},
    default => { 'ovox_major' => $ovox_major },
  }

  $results = run_task('ovadm::upgrade_check', $targets, $params + { 'scope' => 'host' })

  # The compilers serve a copy of the server's code, so it is read once.
  $code = $skip_code_scan ? {
    true    => undef,
    default => run_task('ovadm::upgrade_check', $server_host, $params + { 'scope' => 'code' }),
  }

  # The compilers report to the same OpenVoxDB, so it is asked once.
  $fleet = run_task('ovadm::upgrade_check', $server_host, $params + { 'scope' => 'fleet' })

  # An agent that cannot be reached is one line of the report.
  $agents = $agent_hosts ? {
    undef   => undef,
    default => run_task('ovadm::upgrade_check', $agent_hosts, $params + { 'scope' => 'agent', '_catch_errors' => true }),
  }

  # One report for each node: the server's has the code and the agents'
  # platforms after its own checks.
  $on_server = [$code, $fleet].filter |$set| { $set =~ NotUndef }
  $server_reports = $results.map |$result| {
    $more = $on_server.map |$set| { $set.find($result.target.name) }.filter |$found| { $found =~ NotUndef }.map |$found| { $found.value['checks'] }
    $report = {
      'name'   => $result.target.name,
      'value'  => $result.value,
      'checks' => $result.value['checks'] + $more.flatten,
      'absent' => 'OpenVox Server is not installed',
    }
    $report
  }
  $agent_reports = $agents ? {
    undef   => [],
    default => $agents.map |$result| {
      $result.ok ? {
        true    => { 'name' => $result.target.name, 'value' => $result.value, 'checks' => $result.value['checks'], 'absent' => 'The OpenVox agent is not installed' },
        default => { 'name' => $result.target.name, 'error' => $result.error.msg },
      }
    },
  }

  out::message("ovadm ${ovadm_version}")

  ($server_reports + $agent_reports).each |$report| {
    $value = $report['value']

    if $report['error'] {
      out::message("=== ${report['name']} ===")
      out::message("  ✗ Could not be checked: ${report['error']}")
    } elsif $value['status'] == 'not_installed' {
      out::message("=== ${report['name']} ===")
      out::message("  ✗ ${report['absent']}")
    } else {
      out::message("=== ${report['name']}: ${value['package']} ${value['installed_version']} to OpenVox ${value['ovox_major']} ===")

      $checks = $report['checks']
      $checks.each |$c| {
        $icon = $c['status'] ? {
          'pass'  => '✓',
          'warn'  => '!',
          'skip'  => '-',
          'info'  => 'i',
          default => '✗',
        }
        out::message("  ${icon} ${c['check']}: ${c['detail']}")
        $c['items'].each |$item| {
          out::message("      ${item}")
        }
        if $c['status'] in ['warn', 'fail'] {
          out::message("      See ${c['guide']}")
        }
      }

      $statuses = $checks.map |$c| { $c['status'] }
      $labels = { 'fail' => 'failed', 'warn' => 'to review', 'skip' => 'skipped', 'pass' => 'passed', 'info' => 'for information' }
      $summary = $labels.map |$status, $label| {
        $count = $statuses.filter |$s| { $s == $status }.length
        $count ? {
          0       => undef,
          default => "${count} ${label}",
        }
      }.filter |$part| { $part =~ NotUndef }
      out::message("  ${summary.join(', ')}")
    }
  }

  return({
    'ovadm_version' => $ovadm_version,
    'upgrade_check' => $results,
    'code_check'    => $code,
    'fleet_check'   => $fleet,
    'agent_check'   => $agents,
  })
}

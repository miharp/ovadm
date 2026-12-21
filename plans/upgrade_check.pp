# @summary Report what a major upgrade will need, without changing anything
#
# Looks at what `ovadm::upgrade` and its precheck do not: the settings, files
# and gems on the server, and the code in its environments, that the upgrade
# guide tells you to review before moving to the next major version. Each
# check is reported as passed (✓), a warning (!), a failure (✗), skipped (-,
# it could not be made) or for information (i, nothing was found, which
# proves nothing), and every warning and failure names the section of the
# guide that explains it. Nothing is installed, written or restarted, so the
# plan can run weeks ahead of the upgrade and as often as you like.
#
# A report with no warnings is not a promise that the upgrade is safe. The
# plan checks what can be read from the server; the guide lists the rest.
#
# @param server_host
#   The OpenVox Server node. Its environments are the code that is scanned.
#
# @param compiler_hosts
#   Compiler pool nodes to check as well (Large topology). Each has its own
#   puppet.conf, auth.conf and gems. Their copy of the code is not scanned.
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
#   each node's own checks; and `code_check`, the same for the code on the
#   server, or `undef` with `skip_code_scan`. Each result has a `status`
#   (`pass`, `warn`, `fail` or `not_installed`), the installed version, the
#   major checked and the `checks`, each with a `status`, a `detail`, the
#   `items` found and a `guide` link.
#
plan ovadm::upgrade_check(
  TargetSpec           $server_host,
  Optional[TargetSpec] $compiler_hosts = undef,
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

  out::message("ovadm ${ovadm_version}")

  $results.each |$result| {
    $value = $result.value

    if $value['status'] == 'not_installed' {
      out::message("=== ${result.target.name} ===")
      out::message('  ✗ OpenVox Server is not installed')
    } else {
      out::message("=== ${result.target.name}: ${value['package']} ${value['installed_version']} to OpenVox ${value['ovox_major']} ===")

      $code_result = $code ? {
        undef   => undef,
        default => $code.find($result.target.name),
      }
      $checks = $code_result ? {
        undef   => $value['checks'],
        default => $value['checks'] + $code_result.value['checks'],
      }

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
  })
}

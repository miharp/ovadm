# @summary Install OpenVox Server on compiler hosts, with the server as their CA
#
# @api private
#
# @param compiler_hosts
#   The compiler node(s) to set up
#
# @param server_fqdn
#   FQDN of the server (used for puppet.conf server and ca_server)
#
# @param ovox_version
#   OpenVox Agent version (e.g. '9.5.0'); determines which major repo to enable (openvox8 vs openvox9, openvox9 when no version is given)
#
# @param ovox_server_version
#   Specific openvox-server version to install on compilers; omit for latest
#
# @param environment
#   Puppet environment the compilers' agents ask for; omit for the default
#
plan ovadm::subplans::agent_install(
  TargetSpec          $compiler_hosts,
  String[1]           $server_fqdn,
  Optional[String[1]] $ovox_version        = undef,
  Optional[String[1]] $ovox_server_version = undef,
  Optional[String[1]] $apt_base_url        = undef,
  Optional[String[1]] $yum_base_url        = undef,
  Optional[String[1]] $package_url         = undef,
  Optional[String[1]] $environment         = undef,
) {
  if $package_url {
    run_task('ovadm::install_server', $compiler_hosts, { 'package_url' => $package_url })
  } else {
    $ovox_major = $ovox_version ? {
      undef   => $ovox_server_version ? {
        undef   => 9,
        default => Integer($ovox_server_version.split('\.')[0]),
      },
      default => Integer($ovox_version.split('\.')[0]),
    }

    $repo_params_1 = { 'ovox_major' => $ovox_major }
    $repo_params_2 = $apt_base_url ? {
      undef   => $repo_params_1,
      default => $repo_params_1 + { 'apt_base_url' => $apt_base_url },
    }
    $repo_params = $yum_base_url ? {
      undef   => $repo_params_2,
      default => $repo_params_2 + { 'yum_base_url' => $yum_base_url },
    }
    run_task('ovadm::configure_repo', $compiler_hosts, $repo_params)

    $install_params = $ovox_server_version ? {
      undef   => {},
      default => { 'version' => $ovox_server_version },
    }
    run_task('ovadm::install_server', $compiler_hosts, $install_params)
  }

  $conf_params = {
    'server'    => $server_fqdn,
    'ca_server' => $server_fqdn,
  }
  run_task('ovadm::configure_puppet_conf', $compiler_hosts, $environment ? {
    undef   => $conf_params,
    default => $conf_params + { 'environment' => $environment },
  })
}

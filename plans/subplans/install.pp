# @summary Install OpenVox Server packages on a target
#
# @api private
#
# Configures the OpenVox package repository and installs the openvox-server
# package. The service is left in whatever state the package manager puts it —
# typically auto-started on Debian systems.
#
# @param server_host
#   The target node to install on
#
# @param ovox_version
#   OpenVox Agent version (e.g. '9.5.0'); determines which major repo to enable (openvox8 vs openvox9, openvox9 when no version is given)
#
# @param ovox_server_version
#   Specific openvox-server version to install (e.g. '9.3.0'); omit for latest
#
# @param apt_base_url
#   Base URL of an apt mirror to use instead of https://apt.voxpupuli.org
#
# @param yum_base_url
#   Base URL of a yum/dnf mirror to use instead of https://yum.voxpupuli.org
#
# @param package_url
#   Direct URL to an openvox-server rpm or deb to install instead of the
#   repository's package. The repository is still configured, for dependencies.
#
plan ovadm::subplans::install(
  TargetSpec          $server_host,
  Optional[String[1]] $ovox_version        = undef,
  Optional[String[1]] $ovox_server_version = undef,
  Optional[String[1]] $apt_base_url        = undef,
  Optional[String[1]] $yum_base_url        = undef,
  Optional[String[1]] $package_url         = undef,
) {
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
  run_task('ovadm::configure_repo', $server_host, $repo_params)

  $install_params = $package_url ? {
    undef   => $ovox_server_version ? {
      undef   => {},
      default => { 'version' => $ovox_server_version },
    },
    default => { 'package_url' => $package_url },
  }
  run_task('ovadm::install_server', $server_host, $install_params)
}

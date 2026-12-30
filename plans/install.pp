# @summary Install a new OpenVox Server deployment
#
# Runs prechecks, configures the package repository, installs openvox-server,
# writes puppet.conf, and waits for the service to become ready.
# When compiler_hosts is provided, installs a Large topology.
#
# @param server_host
#   The OpenVox Server node
#
# @param compiler_hosts
#   One or more compiler nodes (Large topology)
#
# @param ovox_version
#   OpenVox Agent version (e.g. '9.5.0'); determines which major repo to
#   enable. With neither this nor ovox_server_version, the plan installs
#   OpenVox 9.
#
# @param ovox_server_version
#   Specific openvox-server version to install (e.g. '9.3.0'); omit for latest
#
# @param dns_alt_names
#   DNS alternative names to embed in the server certificate.
#   Useful when agents connect via a load balancer hostname or alias.
#   They are passed to `puppetserver ca setup`, which creates the server
#   certificate at install time. Adding alt names later means regenerating
#   that certificate.
#
# @param enable_cert_auto_renewal
#   Enable certificate auto-renewal on the CA (allow-auto-renewal in
#   ca.conf) before first service start, so every certificate the CA signs
#   is short-lived and renewed automatically during agent runs.
#   NOTE: renewal only happens when agents run regularly (service, cron,
#   or scheduled runs) — ovadm does not set that up. Nodes that stop
#   checking in are left with an expired certificate once the short TTL
#   elapses. Compilers additionally need a puppetserver restart to serve
#   a renewed certificate. Defaults to false, matching upstream.
#
# @param auto_renewal_cert_ttl
#   TTL for auto-renewed certificates (e.g. '60d', '90d'). Only used when
#   enable_cert_auto_renewal is true; omit to keep the packaged default.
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
# @param environment
#   Puppet environment the nodes' agents ask for from their first run on
#   (`environment` in the `[agent]` section of `puppet.conf`); omit for the
#   server's default, `production`. Matters where that first run applies the
#   site's code to the server or compiler: a control-repo whose pins for this
#   deployment live in another environment would otherwise be applied from
#   `production`, moving the packages ovadm just installed.
#
plan ovadm::install(
  TargetSpec                   $server_host,
  Optional[TargetSpec]         $compiler_hosts           = undef,
  Optional[String[1]]          $ovox_version             = undef,
  Optional[String[1]]          $ovox_server_version      = undef,
  Optional[Array[String[1]]]   $dns_alt_names            = undef,
  Optional[String[1]]          $apt_base_url             = undef,
  Optional[String[1]]          $yum_base_url             = undef,
  Optional[String[1]]          $package_url              = undef,
  Boolean                      $enable_cert_auto_renewal = false,
  Optional[String[1]]          $auto_renewal_cert_ttl    = undef,
  Optional[String[1]]          $environment              = undef,
) {
  # The major version the repository is set up for, as subplans::install
  # works it out, so that precheck checks the Java that major runs.
  $ovox_major = $ovox_version ? {
    undef   => $ovox_server_version ? {
      undef   => 9,
      default => Integer($ovox_server_version.split('\.')[0]),
    },
    default => Integer($ovox_version.split('\.')[0]),
  }

  run_plan('ovadm::subplans::precheck', { 'server_host' => $server_host, 'ovox_major' => $ovox_major })

  run_plan('ovadm::subplans::install', {
    'server_host'         => $server_host,
    'ovox_version'        => $ovox_version,
    'ovox_server_version' => $ovox_server_version,
    'apt_base_url'        => $apt_base_url,
    'yum_base_url'        => $yum_base_url,
    'package_url'         => $package_url,
  })

  run_plan('ovadm::subplans::configure', {
    'server_host'   => $server_host,
    'dns_alt_names' => $dns_alt_names,
    'environment'   => $environment,
  })

  # csr_attributes.yaml must be written before first start — puppetserver reads
  # it when generating its own certificate on initial startup
  run_task('ovadm::set_csr_attributes', $server_host, { 'pp_role' => 'openvox_server' })

  # ca.conf must be in place before first start so even the compilers'
  # initial certificates are issued with the auto-renewal TTL
  if $enable_cert_auto_renewal {
    $renewal_params = $auto_renewal_cert_ttl ? {
      undef   => { 'allow_auto_renewal' => true },
      default => { 'allow_auto_renewal' => true, 'auto_renewal_cert_ttl' => $auto_renewal_cert_ttl },
    }
    run_task('ovadm::configure_ca_renewal', $server_host, $renewal_params)
  }

  # Create the CA before first start, as the PE installer does: `ca setup`
  # produces a root plus an intermediate signing certificate with a 15-year
  # lifetime, where the CA puppetserver generates for itself on first start is
  # a single self-signed certificate that expires with ca_ttl (5 years).
  $ca_setup_params = $dns_alt_names ? {
    undef   => {},
    default => { 'subject_alt_names' => $dns_alt_names.join(',') },
  }
  run_task('ovadm::ca_setup', $server_host, $ca_setup_params)

  run_command('systemctl enable --now puppetserver', $server_host)

  run_task('ovadm::wait_until_service_ready', $server_host)

  if $compiler_hosts {
    $server_fqdn = run_command('hostname -f', $server_host).first.value['stdout'].strip

    run_plan('ovadm::subplans::precheck', { 'server_host' => $compiler_hosts, 'ovox_major' => $ovox_major })

    run_plan('ovadm::subplans::agent_install', {
      'compiler_hosts'      => $compiler_hosts,
      'server_fqdn'         => $server_fqdn,
      'ovox_version'        => $ovox_version,
      'ovox_server_version' => $ovox_server_version,
      'apt_base_url'        => $apt_base_url,
      'yum_base_url'        => $yum_base_url,
      'package_url'         => $package_url,
      'environment'         => $environment,
    })

    run_plan('ovadm::subplans::cert_setup', {
      'compiler_hosts' => $compiler_hosts,
      'server_host'    => $server_host,
      'environment'    => $environment,
    })

    run_task('ovadm::configure_compiler_ssl', $compiler_hosts)

    run_command('systemctl enable --now puppetserver', $compiler_hosts)
  }

  out::message('OpenVox Server installation complete.')
}

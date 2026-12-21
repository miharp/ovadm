# frozen_string_literal: true

require 'spec_helper'
require_relative '../support/ca_fixture'

# The container has no OpenVox, so the package manager is stood in for:
# dpkg-query, dpkg and apt-cache, or rpm and dnf, answer for the packages
# seeded under FAKE_PKG and pass everything else on to the real command.
RSpec.describe 'ovadm::upgrade_check task' do
  include CaFixture

  fake_pkg    = '/tmp/fake-pkg'
  conf        = '/etc/puppetlabs/puppet/puppet.conf'
  auth_conf   = '/etc/puppetlabs/puppetserver/conf.d/auth.conf'
  server_log  = '/var/log/puppetlabs/puppetserver/puppetserver.log'
  reportdir   = '/opt/puppetlabs/server/data/puppetserver/reports'
  agent_gems  = '/opt/puppetlabs/puppet/lib/ruby/gems/3.2.0/specifications'
  server_gems = '/opt/puppetlabs/server/data/puppetserver/jruby-gems/specifications'
  guide       = 'https://docs.openvoxproject.org/openvox/9.x/upgrade_major.html'

  fakes = {
    'dpkg-query' => <<~'FAKE',
      case "$1" in
        -W) if [ -f "$d/$pkg/version" ]; then printf 'install ok installed\t%s' "$(cat "$d/$pkg/version")"; exit 0; fi ;;
        -L) if [ -f "$d/$pkg/version" ]; then cat "$d/$pkg/files"; exit 0; fi ;;
      esac
    FAKE
    'dpkg' => <<~'FAKE',
      if [ "$1" = -V ] && [ -f "$d/$pkg/broken" ]; then echo "dpkg: error: cannot verify" >&2; exit 2; fi
      if [ "$1" = -V ] && [ -f "$d/$pkg/version" ]; then cat "$d/$pkg/verify"; exit 0; fi
    FAKE
    'apt-cache' => <<~'FAKE',
      if [ "$1" = policy ] && [ -f "$d/$pkg/broken" ]; then echo "E: cannot read the package lists" >&2; exit 100; fi
      if [ "$1" = policy ] && [ -f "$d/$pkg/version" ]; then
        printf '%s:\n  Installed: %s\n  Candidate: %s\n  Version table:\n' "$pkg" "$(cat "$d/$pkg/version")" "$(cat "$d/$pkg/candidate")"
        exit 0
      fi
    FAKE
    'rpm' => <<~'FAKE',
      if [ -f "$d/$pkg/version" ]; then
        case "$1" in
          -q)  printf 'install ok installed\t%s' "$(cat "$d/$pkg/version")"; exit 0 ;;
          -ql) cat "$d/$pkg/files"; exit 0 ;;
          -V)  if [ -f "$d/$pkg/broken" ]; then echo "error: rpmdb: cannot open Packages database"; exit 1; fi
               cat "$d/$pkg/verify"; [ ! -s "$d/$pkg/verify" ]; exit ;;
        esac
      fi
    FAKE
    'dnf' => <<~'FAKE'
      if [ "$1" = -q ] && [ "$2" = check-update ]; then
        shift 2
        status=0
        for name in "$@"; do
          if [ -f "$d/$name/broken" ]; then echo "Error: Failed to download metadata for repo" >&2; exit 1; fi
          if [ "$(cat "$d/$name/candidate")" != "$(cat "$d/$name/version")" ]; then
            printf '%s.noarch    %s    openvox\n' "$name" "$(cat "$d/$name/candidate")"
            status=100
          fi
        done
        exit "$status"
      fi
    FAKE
  }

  define_method(:deb?) { @deb ||= run_shell('test -x /usr/bin/dpkg-query')['exit_code'].zero? ? :yes : :no; @deb == :yes }

  define_method(:fake_package_manager) do
    (deb? ? %w[dpkg-query dpkg apt-cache] : %w[rpm dnf]).each do |name|
      run_shell(<<~SH)
        cat > /usr/local/sbin/#{name} <<'OUTER'
        #!/bin/bash
        d=#{fake_pkg}
        pkg="${!#}"
        #{fakes.fetch(name).gsub("\n", "\n        ")}
        exec /usr/bin/#{name} "$@"
        OUTER
        chmod 0755 /usr/local/sbin/#{name}
      SH
    end
  end

  define_method(:unfake_package_manager) do
    run_shell("rm -rf #{fake_pkg}; cd /usr/local/sbin && rm -f dpkg-query dpkg apt-cache rpm dnf puppet")
  end

  # A package the stand-ins report as installed. `candidate` is what the
  # repository offers, `files` what the package owns, `verify` what
  # `dpkg -V` or `rpm -V` prints. With `broken`, asking the repositories
  # about the package or verifying it fails, as with a damaged database.
  define_method(:package) do |name, version, candidate: version, files: [], verify: '', broken: false|
    dir = "#{fake_pkg}/#{name}"
    run_shell(<<~SH)
      mkdir -p #{dir}
      printf '%s' #{Shellwords.escape(version)} > #{dir}/version
      printf '%s' #{Shellwords.escape(candidate)} > #{dir}/candidate
      printf '%s\\n' #{files.map { |f| Shellwords.escape(f) }.join(' ')} > #{dir}/files
      printf '%s' #{Shellwords.escape(verify)} > #{dir}/verify
      #{broken ? 'touch' : 'rm -f'} #{dir}/broken
    SH
  end

  define_method(:write) do |path, content|
    run_shell("mkdir -p #{File.dirname(path)} && cat > #{path} <<'CONTENT'\n#{content}CONTENT\n")
  end

  define_method(:reset) do
    run_shell("rm -rf #{fake_pkg} /etc/puppetlabs /var/log/puppetlabs /opt/puppetlabs/server /opt/puppetlabs/puppet/lib /usr/local/sbin/puppet")
  end

  # A server on the latest 8.x with nothing the upgrade guide warns about.
  define_method(:clean_server) do |version: '8.13.0-1'|
    reset
    package('openvox-server', version)
    package('openvox-agent', '8.26.1-1', files: ["#{agent_gems}/puppet-8.26.1.gemspec"])
    write(conf, "[main]\ncertname = ovox.example.com\n\n[server]\nreports = puppetdb\n")
    write(auth_conf, "authorization: {}\n")
    write(server_log, "2026-12-21T10:00:00.000Z INFO  [main] [p.s.j.jruby-puppet-service] JRuby version info: jruby 9.4.12.1\n")
    write("#{agent_gems}/puppet-8.26.1.gemspec", "# packaged\n")
  end

  define_method(:task) { |params = {}| run_bolt_task('ovadm::upgrade_check', params) }
  define_method(:check) { |result, name| result.result['checks'].find { |c| c['check'] == name } }

  # debian:12 is in the matrix and has no OpenVox Server 9 packages.
  define_method(:no_server_packages?) do
    @no_server_packages ||= run_shell('. /etc/os-release; echo "$ID $VERSION_ID"')['stdout'].strip == 'debian 12' ? :yes : :no
    @no_server_packages == :yes
  end

  context 'without the agent Ruby' do
    before(:context) { unlink_agent_ruby }

    it 'reports not_installed and no checks' do
      result = task
      expect(result.exit_code).to eq(0)
      expect(result.result).to include('status' => 'not_installed', 'installed_version' => nil, 'checks' => [])
    end
  end

  context 'with the agent Ruby' do
    before(:context) do
      link_agent_ruby
      fake_package_manager
    end

    after(:context) do
      reset
      unfake_package_manager
      unlink_agent_ruby
    end

    it 'reports not_installed on a host without OpenVox Server' do
      reset
      result = task
      expect(result.exit_code).to eq(0)
      expect(result.result).to include('status' => 'not_installed', 'package' => nil, 'checks' => [])
    end

    context 'on a server with nothing to review' do
      before(:context) { clean_server }

      let(:result) { task }

      it 'checks an upgrade to the next major' do
        expect(result.exit_code).to eq(0)
        expect(result.result).to include('package' => 'openvox-server', 'installed_version' => '8.13.0-1', 'ovox_major' => 9)
        expect(result.result['platform']).to be_a(String)
      end

      it 'makes every check and links each one to the guide' do
        expect(result.result['checks'].map { |c| c['check'] }).to eq(
          %w[server_packages latest_release removed_settings auth_conf report_storage deprecation_warnings agent_gems server_gems]
        )
        expect(result.result['checks'].map { |c| c['guide'] }).to all(start_with("#{guide}#"))
      end

      it 'says whether server packages are built for the platform' do
        packages = check(result, 'server_packages')
        if no_server_packages?
          expect(packages).to include('status' => 'fail', 'detail' => a_string_matching(/No OpenVox Server 9 packages are built for Debian/))
        else
          expect(packages).to include('status' => 'pass', 'detail' => a_string_matching(/OpenVox Server 9 packages are built for/))
        end
      end

      it 'passes everything else' do
        others = result.result['checks'].reject { |c| c['check'] == 'server_packages' }
        expect(others.map { |c| [c['check'], c['status'], c['items']] }).to all(match([a_kind_of(String), 'pass', []]))
        expect(result.result['status']).to eq(no_server_packages? ? 'fail' : 'pass')
      end
    end

    context 'on a server with something to review in every check' do
      before(:context) do
        clean_server
        modified = deb? ? "??5??????   c #{auth_conf}\n" : "S.5....T.  c #{auth_conf}\n"
        package('openvox-server', '8.12.1-1', candidate: '8.13.0-1', verify: modified)
        package('openvoxdb-termini', '8.12.0-1', candidate: '8.12.0-1')
        write(conf, <<~CONF)
          [main]
          certname = ovox.example.com
          pluginsync = true
          # configprint = all

          [server]
          environment_data_provider = hiera

          [agent]
          reports = store
        CONF
        write(server_log, <<~LOG)
          2026-12-21T10:00:00.000Z INFO  [main] [p.s.j.jruby-puppet-service] JRuby version info: jruby 9.4.12.1
          2026-12-21T10:01:00.000Z WARN  [qtp1-41] [puppetserver] Puppet The function 'hiera' is deprecated in favor of using 'lookup'.
          2026-12-21T10:02:00.000Z WARN  [qtp1-42] [puppetserver] Puppet The function 'hiera' is deprecated in favor of using 'lookup'.
          2026-12-21T10:03:00.000Z WARN  [qtp1-43] [puppetserver] Puppet Setting 'pluginsync' is deprecated.
        LOG
        write("#{agent_gems}/r10k-5.0.2.gemspec", "# added\n")
        write("#{server_gems}/hiera-eyaml-4.3.0.gemspec", "# added\n")
        run_shell("mkdir -p #{reportdir}/web1.example.com #{reportdir}/web2.example.com #{reportdir}/gone.example.com && " \
                  "touch -d '30 days ago' #{reportdir}/gone.example.com")
      end

      let(:result) { task }

      it 'has nothing that passes but the platform' do
        expect(result.exit_code).to eq(0)
        expect(result.result['status']).to eq(no_server_packages? ? 'fail' : 'warn')
        others = result.result['checks'].reject { |c| c['check'] == 'server_packages' }
        expect(others.map { |c| c['status'] }).to all(eq('warn'))
      end

      it 'names the package that is behind its latest release' do
        expect(check(result, 'latest_release')).to include(
          'items' => ['openvox-server 8.12.1-1 is installed, 8.13.0-1 is available'],
          'guide' => "#{guide}#before-you-upgrade"
        )
      end

      it 'names the removed settings, with section and line, and not the one commented out' do
        expect(check(result, 'removed_settings')).to include(
          'detail' => a_string_matching(/sets 2 settings that OpenVox 9 removes, and then ignores/),
          'items' => ['pluginsync in [main], line 3', 'environment_data_provider in [server], line 7']
        )
      end

      it 'says a modified auth.conf keeps its rules' do
        beside = deb? ? 'auth.conf.dpkg-dist' : 'auth.conf.rpmnew'
        expect(check(result, 'auth_conf')['detail']).to match(/differs from the packaged file.*#{Regexp.escape(beside)}/)
      end

      it 'counts the nodes with recent reports when the server does not set reports' do
        expect(check(result, 'report_storage')['detail']).to match(/reports is not set, and .* has reports from 2 nodes in the last 7 days/)
      end

      it 'groups the deprecation warnings, the most frequent first' do
        expect(check(result, 'deprecation_warnings')).to include(
          'detail' => a_string_matching(/Deprecation warnings in .*: 3 lines, 2 distinct messages\./),
          'items' => [
            "2x Puppet The function 'hiera' is deprecated in favor of using 'lookup'.",
            "1x Puppet Setting 'pluginsync' is deprecated.",
          ]
        )
      end

      it 'lists the gems the packages did not bring' do
        expect(check(result, 'agent_gems')['items']).to eq(['r10k-5.0.2'])
        expect(check(result, 'server_gems')['items']).to eq(['hiera-eyaml-4.3.0'])
      end
    end

    it 'takes a newer revision of the same release for a newer package' do
      clean_server
      package('openvox-server', '8.13.0-1', candidate: '8.13.0-2')
      expect(check(task, 'latest_release')).to include(
        'status' => 'warn', 'items' => ['openvox-server 8.13.0-1 is installed, 8.13.0-2 is available']
      )
    end

    it 'does not take an older version in the repository for a newer one' do
      clean_server
      package('openvox-server', '8.13.0-2', candidate: deb? ? '8.13.0-1' : '8.13.0-2')
      expect(check(task, 'latest_release')['status']).to eq('pass')
    end

    context 'report storage' do
      before(:context) do
        clean_server
        write(conf, "[main]\ncertname = ovox.example.com\n")
      end

      it 'passes when only old reports are on disk' do
        run_shell("mkdir -p #{reportdir}/gone.example.com && touch -d '30 days ago' #{reportdir}/gone.example.com")
        expect(check(task, 'report_storage')).to include('status' => 'pass', 'detail' => a_string_matching(/nothing was written/))
      end

      it 'passes when reports is set, whatever is on disk' do
        run_shell("mkdir -p #{reportdir}/web1.example.com")
        write(conf, "[main]\ncertname = ovox.example.com\nreports = store,puppetdb\n")
        expect(check(task, 'report_storage')).to include('status' => 'pass', 'detail' => a_string_matching(/reports = store,puppetdb is set/))
      end

      it 'looks where puppet says the reports and the configuration are' do
        write('/srv/puppet.conf', "[main]\ncertname = ovox.example.com\n")
        run_shell('mkdir -p /srv/reports/web1.example.com')
        write('/usr/local/sbin/puppet', "#!/bin/bash\nprintf 'config = /srv/puppet.conf\\nreportdir = /srv/reports\\n'\n")
        run_shell('chmod 0755 /usr/local/sbin/puppet')
        expect(check(task, 'report_storage')).to include('status' => 'warn', 'detail' => a_string_matching(%r{/srv/reports has reports from 1 node in}))
        run_shell('rm -rf /usr/local/sbin/puppet /srv/puppet.conf /srv/reports')
      end
    end

    context 'what cannot be checked' do
      it 'skips the checks whose files are missing, and counts that as a warning' do
        reset
        package('openvox-server', '8.13.0-1')
        result = task
        expect(%w[removed_settings report_storage deprecation_warnings agent_gems].map { |name| check(result, name)['status'] }).to all(eq('skip'))
        expect(result.result['status']).to eq(no_server_packages? ? 'fail' : 'warn')
      end

      it 'skips the release check when the repository is for another major' do
        clean_server
        package('openvox-server', '8.13.0-1', candidate: '9.1.0-1')
        expect(check(task, 'latest_release')).to include(
          'status' => 'skip', 'items' => ['openvox-server 8.13.0-1 is installed, the repository offers 9.1.0-1']
        )
      end

      it 'skips the release check and the auth.conf check when the package manager fails' do
        clean_server
        package('openvox-server', '8.13.0-1', broken: true)
        result = task
        expect(check(result, 'latest_release')['status']).to eq('skip')
        expect(check(result, 'auth_conf')).to include('status' => 'skip', 'detail' => a_string_matching(/Could not verify/))
      end

      it 'does not take a change of mode or owner for a modified auth.conf' do
        clean_server
        package('openvox-server', '8.13.0-1', verify: deb? ? "??5??????   c /etc/default/puppetserver\n" : ".M.......  c #{auth_conf}\n")
        expect(check(task, 'auth_conf')['status']).to eq('pass')
      end
    end

    context 'the major versions' do
      it 'has nothing to check on a server already on the target' do
        clean_server(version: '9.1.0-1')
        result = task('ovox_major' => 9)
        expect(result.result).to include('status' => 'pass', 'ovox_major' => 9)
        expect(result.result['checks'].map { |c| c['check'] }).to eq(['installed_version'])
      end

      it 'fails, with one check, on a server two majors behind' do
        reset
        package('puppetserver', '7.17.3-1')
        result = task('ovox_major' => 9)
        expect(result.exit_code).to eq(0)
        expect(result.result).to include('status' => 'fail', 'package' => 'puppetserver')
        expect(result.result['checks']).to match([a_hash_including('check' => 'installed_version', 'status' => 'fail', 'detail' => a_string_matching(/Upgrade to the latest 8\.x first/))])
      end

      it 'fails the task for a major it has no checks for' do
        clean_server(version: '9.1.0-1')
        result = task
        expect(result.exit_code).to eq(1)
        expect(result.result['_error']).to include('kind' => 'ovadm/upgrade-check', 'msg' => a_string_matching(/no checks for an upgrade to OpenVox 10/))
      end
    end
  end
end

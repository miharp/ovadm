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

  # The host's own checks, unless the example asks for another scope.
  define_method(:task) { |params = {}| run_bolt_task('ovadm::upgrade_check', { 'scope' => 'host' }.merge(params)) }
  define_method(:code_task) { |params = {}| task({ 'scope' => 'code' }.merge(params)) }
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

  it 'writes its result and nothing else' do
    write('/tmp/upgrade_check.sh', File.read(File.expand_path('../../../tasks/upgrade_check.sh', __dir__)))
    output = run_shell('bash /tmp/upgrade_check.sh; rm -f /tmp/upgrade_check.sh')
    expect(output['stderr']).to eq('')
    expect(JSON.parse(output['stdout'])).to include('status')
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

      it 'looks where puppet says the configuration is' do
        write('/srv/puppet.conf', "[main]\ncertname = ovox.example.com\nreports = http\n")
        write('/usr/local/sbin/puppet', "#!/bin/bash\nprintf 'config = /srv/puppet.conf\\n'\n")
        run_shell('chmod 0755 /usr/local/sbin/puppet')
        expect(check(task, 'report_storage')).to include('status' => 'pass', 'detail' => 'reports = http is set in /srv/puppet.conf and keeps its value.')
        run_shell('rm -rf /usr/local/sbin/puppet /srv/puppet.conf')
      end

      # `puppet config print reportdir` gives the agent's directory, under
      # the agent's vardir, and the server writes none of its reports there.
      it "looks in the server's report directory, not in the one puppet prints" do
        write(conf, "[main]\ncertname = ovox.example.com\n")
        write('/usr/local/sbin/puppet', "#!/bin/bash\nprintf 'reportdir = /opt/puppetlabs/puppet/cache/reports\\n'\n")
        run_shell("chmod 0755 /usr/local/sbin/puppet && rm -rf #{reportdir} && mkdir -p #{reportdir}/web1.example.com")
        expect(check(task, 'report_storage')).to include('status' => 'warn', 'detail' => a_string_matching(/\Areports is not set, and #{reportdir} has reports from 1 node in/))
        run_shell("rm -rf /usr/local/sbin/puppet #{reportdir}")
      end

      context 'with the report directory somewhere else' do
        server_conf = '/etc/puppetlabs/puppetserver/conf.d/puppetserver.conf'

        before do
          write(conf, "[main]\ncertname = ovox.example.com\n")
          run_shell("rm -rf #{reportdir} /srv/data /srv/reports && mkdir -p #{reportdir}/packaged.example.com")
        end

        after(:context) { run_shell("rm -rf #{server_conf} /srv/data /srv/reports #{reportdir}") }

        it 'goes by server-var-dir in puppetserver.conf, and not by a comment that names it' do
          write(server_conf, "jruby-puppet: {\n    # server-var-dir: /srv/comment\n    server-var-dir: /srv/data\n}\n")
          run_shell('mkdir -p /srv/data/reports/web1.example.com /srv/data/reports/web2.example.com')
          expect(check(task, 'report_storage')).to include('status' => 'warn', 'detail' => a_string_matching(%r{/srv/data/reports has reports from 2 nodes in}))
        end

        it 'goes by reportdir where puppet.conf sets it, with $vardir filled in' do
          write(server_conf, "jruby-puppet: {\n    server-var-dir: /srv/data\n}\n")
          run_shell('mkdir -p /srv/reports/web1.example.com /srv/data/own/web1.example.com /srv/data/own/web2.example.com /srv/data/own/web3.example.com')
          write(conf, "[main]\ncertname = ovox.example.com\nreportdir = /srv/main\n\n[server]\nreportdir = \"/srv/reports\"\n")
          expect(check(task, 'report_storage')['detail']).to match(%r{/srv/reports has reports from 1 node in})
          write(conf, "[main]\ncertname = ovox.example.com\nreportdir = $vardir/own\n")
          expect(check(task, 'report_storage')['detail']).to match(%r{/srv/data/own has reports from 3 nodes in})
          write(conf, "[main]\ncertname = ovox.example.com\n")
        end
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

    context 'the code in the environments' do
      environments = '/etc/puppetlabs/code/environments'
      production   = "#{environments}/production"

      define_method(:metadata) do |name, version, requirements|
        JSON.generate('name' => name, 'version' => version,
                      'requirements' => requirements.map { |entry, range| { 'name' => entry, 'version_requirement' => range } }) + "\n"
      end

      context 'with something to review in every check' do
        before(:context) do
          clean_server
          write("#{production}/environment.conf", "modulepath = site-modules:modules:$basemodulepath\n")
          write("#{production}/manifests/site.pp", <<~PP)
            node default {
              # Deferred('commented', [])
              $secret = Deferred('vault_lookup::lookup', ['secret/db'])
            }
          PP
          write("#{production}/modules/stdlib/metadata.json", metadata('puppetlabs-stdlib', '9.4.1', 'puppet' => '>= 7.0.0 < 9.0.0'))
          write("#{production}/modules/nginx/metadata.json",
                metadata('puppet-nginx', '7.0.0', 'puppet' => '>= 8.0.0 < 9.0.0', 'openvox' => '>= 8.19.0 < 10.0.0'))
          write("#{production}/modules/legacy/lib/facter/legacy.rb", <<~RB)
            Facter.add(:legacy_release, ldapname: 'release') do
              setcode { open("|/usr/bin/lsb_release -rs").read.chomp }
            end
            # require 'base64'
            require 'multi_json'
            Facter::Util::Resolution.exec('uname -r')
            Facter::Core::Execution.execute('uname -r', time_limit: 5)
            Facter::Core::Execution.execute('uname -r', timeout: 5)
          RB
          write("#{production}/site-modules/profile/manifests/secrets.pp", "class profile::secrets {\n  $token = Deferred('profile::token')\n#{"\n" * 8}  $other = Deferred('profile::other')\n}\n")
          write("#{production}/site-modules/profile/lib/puppet/reports/webhook.rb", <<~RB)
            require 'net/http'
            request = Net::HTTP::Post.new('/reports')
            request.body = '{}'
          RB
          write("#{production}/site-modules/profile/lib/puppet/reports/typed.rb", <<~RB)
            request = Net::HTTP::Post.new('/reports')
            request['Content-Type'] = 'application/json'
          RB
          run_shell("cp -a #{production} #{environments}/staging")
          write('/etc/puppetlabs/code/modules/base/metadata.json', metadata('example-base', '1.0.0', 'openvox' => '8.x'))
        end

        let(:result) { code_task }

        it 'makes the four code checks and none of the host checks' do
          expect(result.exit_code).to eq(0)
          expect(result.result['checks'].map { |c| [c['check'], c['status']] }).to eq(
            [%w[module_metadata warn], %w[deferred_functions warn], %w[ruby_code warn], %w[fact_code warn]]
          )
          expect(result.result['status']).to eq('warn')
        end

        it 'lists the modules whose metadata excludes the major, once for all the environments they are in' do
          expect(check(result, 'module_metadata')).to include(
            'detail' => a_string_matching(%r{The metadata\.json of 2 modules in 2 environments under #{environments} does not admit OpenVox 9}),
            'items' => [
              'example-base 1.0.0: openvox 8.x (/etc/puppetlabs/code/modules)',
              'puppetlabs-stdlib 9.4.1: puppet >= 7.0.0 < 9.0.0 (production, staging)',
            ],
            'guide' => "#{guide}#test-then-upgrade"
          )
        end

        it 'goes by the openvox requirement where a module has both' do
          expect(check(result, 'module_metadata')['items'].join).not_to include('puppet-nginx')
        end

        it 'finds Deferred in the manifests of the environment and of its modules, in line order, and not in a comment' do
          expect(check(result, 'deferred_functions')).to include(
            'items' => [
              'manifests/site.pp:3 (production, staging)',
              'site-modules/profile/manifests/secrets.pp:2 (production, staging)',
              'site-modules/profile/manifests/secrets.pp:11 (production, staging)',
            ],
            'guide' => "#{guide}#deferred-functions-are-preprocessed-again-by-default"
          )
        end

        it 'finds the Ruby 4.0 patterns, with file and line' do
          expect(check(result, 'ruby_code')).to include(
            'detail' => a_string_matching(/\A3 lines in the modules' Ruby code/),
            'items' => [
              'modules/legacy/lib/facter/legacy.rb:2: open with a pipe no longer runs a command (production, staging)',
              'modules/legacy/lib/facter/legacy.rb:5: requires multi_json, which no longer comes with the agent (production, staging)',
              'site-modules/profile/lib/puppet/reports/webhook.rb:2: Net::HTTP no longer sets a Content-Type for a request with a body, ' \
              'and this file sets none (production, staging)',
            ],
            'guide' => "#{guide}#review-ruby-code-for-ruby-40"
          )
        end

        it 'finds the OpenFact 6 patterns' do
          expect(check(result, 'fact_code')).to include(
            'items' => [
              'modules/legacy/lib/facter/legacy.rb:1: the ldapname option is removed, and the fact resolves to nothing (production, staging)',
              'modules/legacy/lib/facter/legacy.rb:6: this call is deprecated, use Facter::Core::Execution.execute or .which (production, staging)',
              'modules/legacy/lib/facter/legacy.rb:7: time_limit and limit are deprecated, use timeout (production, staging)',
            ],
            'guide' => "#{guide}#review-custom-facts-for-openfact-6"
          )
        end

        it 'makes the host checks, the code checks and the check of the agents by default' do
          checks = run_bolt_task('ovadm::upgrade_check').result['checks'].map { |c| c['check'] }
          expect(checks.first).to eq('server_packages')
          expect(checks.last(5)).to eq(%w[module_metadata deferred_functions ruby_code fact_code agent_platforms])
          expect(checks.length).to eq(13)
        end
      end

      context 'with nothing the scan knows of' do
        before(:context) do
          clean_server
          write("#{production}/modules/nginx/metadata.json", metadata('puppet-nginx', '7.0.0', 'openvox' => '>= 8.19.0 < 10.0.0'))
          write("#{production}/modules/nginx/manifests/init.pp", "class nginx {}\n")
          write("#{production}/modules/nginx/lib/facter/nginx_version.rb", "Facter.add(:nginx_version) { setcode { Facter::Core::Execution.execute('nginx -v') } }\n")
        end

        let(:result) { code_task }

        it 'passes the metadata and Deferred checks' do
          expect(check(result, 'module_metadata')['status']).to eq('pass')
          expect(check(result, 'deferred_functions')).to include('status' => 'pass', 'detail' => 'No Deferred in 1 manifest.')
        end

        it 'does not call a clean scan of the Ruby code a pass' do
          expect(check(result, 'ruby_code')).to include('status' => 'info', 'detail' => a_string_matching(/None of the known patterns in 1 Ruby file\. That is not a test/))
          expect(check(result, 'fact_code')['status']).to eq('info')
        end

        it 'leaves the information out of the overall status' do
          expect(result.result['status']).to eq('pass')
        end
      end

      it 'lists the first 100 findings of a check and says how many there are' do
        clean_server
        write("#{production}/modules/vault/manifests/init.pp", "  $secret = Deferred('vault::lookup')\n" * 101)
        deferred = check(code_task, 'deferred_functions')
        expect(deferred['detail']).to match(/Deferred is used in 101 places\..*The first 100 are below\./)
        expect(deferred['items'].length).to eq(100)
        expect(deferred['items'].last).to eq('modules/vault/manifests/init.pp:100 (production)')
      end

      it 'reads a requirement as a range, and flags only those that leave the whole major out' do
        clean_server
        { 'minor' => '9.1.x', 'between' => '>= 9.2.0 < 9.5.0', 'tilde' => '~> 9.1', 'either' => '7.x || 9.x',
          'old' => '8.x', 'capped' => '>= 8.19.0 < 9.0.0', 'later' => '>= 10.0.0' }.each do |name, range|
          write("#{production}/modules/#{name}/metadata.json", metadata("example-#{name}", '1.0.0', 'openvox' => range))
        end
        expect(check(code_task, 'module_metadata')['items']).to eq(
          [
            'example-capped 1.0.0: openvox >= 8.19.0 < 9.0.0 (production)',
            'example-later 1.0.0: openvox >= 10.0.0 (production)',
            'example-old 1.0.0: openvox 8.x (production)',
          ]
        )
      end

      it 'fills in $codedir and $environment in the modulepath of environment.conf' do
        clean_server
        write("#{production}/environment.conf", "modulepath = modules:$codedir/shared-modules:/srv/by-env/${environment}:$basemodulepath\n")
        write('/etc/puppetlabs/code/shared-modules/shared/metadata.json', metadata('example-shared', '1.0.0', 'openvox' => '< 9.0.0'))
        write('/srv/by-env/production/own/metadata.json', metadata('example-own', '1.0.0', 'openvox' => '< 9.0.0'))
        expect(check(code_task, 'module_metadata')['items']).to eq(
          ['example-own 1.0.0: openvox < 9.0.0 (production)', 'example-shared 1.0.0: openvox < 9.0.0 (production)']
        )
        run_shell('rm -rf /srv/by-env')
      end

      context 'the main manifest' do
        before(:each) do
          clean_server
          write("#{production}/modules/nginx/manifests/init.pp", "class nginx {}\n")
          write("#{production}/manifests/site.pp", "$unused = Deferred('in::the::default::directory')\n")
        end

        it 'is the file environment.conf names' do
          write("#{production}/environment.conf", "manifest = site.pp\n")
          write("#{production}/site.pp", "node default {\n  $secret = Deferred('vault::lookup')\n}\n")
          expect(check(code_task, 'deferred_functions')['items']).to eq(['site.pp:2 (production)'])
        end

        it 'is the directory environment.conf names, read all the way down' do
          write("#{production}/environment.conf", "manifest = nodes\n")
          write("#{production}/nodes/web/web.pp", "$secret = Deferred('vault::lookup')\n")
          expect(check(code_task, 'deferred_functions')['items']).to eq(['nodes/web/web.pp:1 (production)'])
        end

        it 'is default_manifest for every environment when per-environment manifests are disabled' do
          write("#{production}/environment.conf", "manifest = site.pp\n")
          write("#{production}/site.pp", "$ignored = Deferred('not::read')\n")
          write('/srv/manifests/site.pp', "$secret = Deferred('vault::lookup')\n")
          write('/usr/local/sbin/puppet', "#!/bin/bash\nprintf 'default_manifest = /srv/manifests\\ndisable_per_environment_manifest = true\\n'\n")
          run_shell('chmod 0755 /usr/local/sbin/puppet')
          expect(check(code_task, 'deferred_functions')['items']).to eq(['/srv/manifests/site.pp:1 (production)'])
          run_shell('rm -rf /usr/local/sbin/puppet /srv/manifests')
        end
      end

      it 'skips the four checks where there are no modules' do
        clean_server
        result = code_task
        expect(result.result['checks'].map { |c| c['status'] }).to eq(%w[skip skip skip skip])
        expect(result.result['status']).to eq('warn')
      end

      it 'looks where puppet says the environments and the base modules are' do
        clean_server
        write('/srv/environments/production/modules/stdlib/metadata.json', metadata('puppetlabs-stdlib', '9.4.1', 'puppet' => '>= 7.0.0 < 9.0.0'))
        write('/srv/modules/base/metadata.json', metadata('example-base', '1.0.0', 'openvox' => '< 9.0.0'))
        write('/usr/local/sbin/puppet', "#!/bin/bash\nprintf 'environmentpath = /srv/environments\\nbasemodulepath = /srv/modules\\n'\n")
        run_shell('chmod 0755 /usr/local/sbin/puppet')
        expect(check(code_task, 'module_metadata')['items']).to eq(
          ['example-base 1.0.0: openvox < 9.0.0 (/srv/modules)', 'puppetlabs-stdlib 9.4.1: puppet >= 7.0.0 < 9.0.0 (production)']
        )
        run_shell('rm -rf /usr/local/sbin/puppet /srv/environments /srv/modules')
      end

      it 'has no code checks for a server that is not on the major before' do
        clean_server(version: '9.1.0-1')
        result = code_task('ovox_major' => 9)
        expect(result.result).to include('status' => 'pass', 'checks' => [])
      end
    end

    context 'the agents in OpenVoxDB' do
      pdb_conf = '/etc/puppetlabs/puppet/puppetdb.conf'
      pdb_dir  = '/tmp/fake-pdb'
      ssl      = '/etc/puppetlabs/puppet/ssl'

      # A stand-in for OpenVoxDB: it answers every request with facts.json
      # and the status in `status`, and notes the request line and the
      # subject of the client's certificate. With `tls` it serves with the
      # host's certificate and takes no client without one from the same CA.
      pdb_server = <<~'RB'
        require 'openssl'
        require 'socket'

        port, dir, tls = ARGV
        server = TCPServer.new('0.0.0.0', port.to_i)
        if tls
          ssl, certname = '/etc/puppetlabs/puppet/ssl', Socket.gethostname
          context = OpenSSL::SSL::SSLContext.new
          context.cert        = OpenSSL::X509::Certificate.new(File.read("#{ssl}/certs/#{certname}.pem"))
          context.key         = OpenSSL::PKey.read(File.read("#{ssl}/private_keys/#{certname}.pem"))
          context.ca_file     = "#{ssl}/certs/ca.pem"
          context.verify_mode = OpenSSL::SSL::VERIFY_PEER | OpenSSL::SSL::VERIFY_FAIL_IF_NO_PEER_CERT
          server = OpenSSL::SSL::SSLServer.new(server, context)
        end
        loop do
          client = begin
            server.accept
          rescue StandardError
            next
          end
          begin
            request = client.gets
            next if request.nil?

            nil while (line = client.gets) && line != "\r\n"
            File.write("#{dir}/request", request)
            File.write("#{dir}/peer", client.respond_to?(:peer_cert) && client.peer_cert ? client.peer_cert.subject.to_s : '')
            status = File.exist?("#{dir}/status") ? File.read("#{dir}/status").strip : '200 OK'
            body = File.exist?("#{dir}/facts.json") ? File.read("#{dir}/facts.json") : '[]'
            client.write("HTTP/1.1 #{status}\r\nContent-Type: application/json\r\nContent-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n#{body}")
          rescue StandardError => e
            warn e.message
          ensure
            client.close
          end
        end
      RB

      define_method(:start_pdb) do |port, tls: false|
        write("#{pdb_dir}/server.rb", pdb_server)
        out = run_shell(<<~SH)
          cd #{pdb_dir}
          nohup #{CaFixture::AGENT_RUBY} server.rb #{port} #{pdb_dir} #{tls ? 'tls' : ''} > server-#{port}.log 2>&1 &
          echo $! >> pids
          for _ in $(seq 1 50); do
            if (exec 3<>/dev/tcp/127.0.0.1/#{port}) 2>/dev/null; then exit 0; fi
            sleep 0.1
          done
          cat server-#{port}.log
          exit 1
        SH
        raise "the stand-in for OpenVoxDB did not start: #{out}" unless out['exit_code']&.zero?
      end

      define_method(:stop_pdb) do
        run_shell("if [ -f #{pdb_dir}/pids ]; then while read -r pid; do kill \"$pid\" 2>/dev/null; done < #{pdb_dir}/pids; fi; rm -rf #{pdb_dir}")
      end

      # The os fact of a node, as OpenVoxDB returns it.
      define_method(:os_fact) do |certname, name, major, family: 'RedHat'|
        { 'certname' => certname, 'environment' => 'production', 'name' => 'os',
          'value' => { 'name' => name, 'family' => family, 'release' => { 'major' => major, 'full' => major } } }
      end

      define_method(:nodes) { |facts| write("#{pdb_dir}/facts.json", "#{JSON.generate(facts)}\n") }
      define_method(:fleet_task) { |params = {}| task({ 'scope' => 'fleet' }.merge(params)) }

      before(:context) do
        clean_server
        run_shell("mkdir -p #{pdb_dir}")
        start_pdb(18_080)
      end

      before do
        run_shell("rm -f #{pdb_dir}/status #{pdb_dir}/request #{pdb_dir}/peer")
        write(pdb_conf, "[main]\nserver_urls = http://127.0.0.1:18080\nsoft_write_failure = false\n")
      end

      after(:context) { stop_pdb }

      context 'on a server with no puppetdb.conf' do
        routes = '/etc/puppetlabs/puppet/routes.yaml'

        before { run_shell("rm -f #{pdb_conf} #{routes}") }

        after(:context) do
          run_shell("rm -f #{routes}")
          clean_server
        end

        it 'has nothing to say of the agents of a server that sends nothing to OpenVoxDB, and does not count that' do
          write(conf, "[main]\ncertname = ovox.example.com\nstoreconfigs_backend = puppetdb\n\n[server]\nreports = store, http\n\n[agent]\nreports = puppetdb\n")
          write(routes, "---\nagent:\n  facts:\n    terminus: puppetdb\nserver:\n  facts:\n    terminus: yaml\n")
          result = fleet_task
          expect(result.exit_code).to eq(0)
          expect(result.result['checks']).to match(
            [a_hash_including('check' => 'agent_platforms', 'status' => 'info',
                              'detail' => a_string_matching(/sends nothing to OpenVoxDB \(no #{pdb_conf}, and no puppetdb terminus in #{conf} or #{routes}\)/))]
          )
          expect(result.result['status']).to eq('pass')
        end

        # The terminus goes to https://puppetdb:8081 when nothing names
        # another, and no host of that name answers in the container.
        {
          'reports' => "[server]\nreports = \"store,puppetdb\"\n",
          'storeconfigs' => "[master]\nstoreconfigs = true\nstoreconfigs_backend = puppetdb\n",
        }.each do |setting, settings|
          it "asks the default OpenVoxDB of a server that sends to it through #{setting}" do
            write(conf, "[main]\ncertname = ovox.example.com\n\n#{settings}")
            result = fleet_task
            expect(check(result, 'agent_platforms')).to include(
              'status' => 'skip',
              'detail' => a_string_matching(%r{Could not ask OpenVoxDB .* https://puppetdb:8081: .* is where the server sends by default: #{pdb_conf} names no server_urls\.})
            )
            expect(result.result['status']).to eq('warn')
          end
        end

        it 'asks the default OpenVoxDB of a server that sends to it through routes.yaml' do
          write(conf, "[main]\ncertname = ovox.example.com\n")
          write(routes, "---\nserver:\n  facts:\n    terminus: puppetdb\n    cache: yaml\n")
          expect(check(fleet_task, 'agent_platforms')).to include('status' => 'skip', 'detail' => a_string_matching(%r{https://puppetdb:8081: }))
        end

        it 'looks for routes.yaml where puppet says it is' do
          write(conf, "[main]\ncertname = ovox.example.com\n")
          write('/srv/conf/routes.yaml', "---\nmaster:\n  catalog:\n    cache: puppetdb\n")
          write('/usr/local/sbin/puppet', "#!/bin/bash\nprintf 'route_file = /srv/conf/routes.yaml\\n'\n")
          run_shell('chmod 0755 /usr/local/sbin/puppet')
          expect(check(fleet_task, 'agent_platforms')).to include('status' => 'skip', 'detail' => a_string_matching(%r{https://puppetdb:8081: }))
          run_shell('rm -rf /usr/local/sbin/puppet /srv/conf')
        end
      end

      it 'asks the default OpenVoxDB when puppetdb.conf names no server_urls' do
        write(conf, "[main]\ncertname = ovox.example.com\n")
        write(pdb_conf, "[main]\nsoft_write_failure = true\n")
        expect(check(fleet_task, 'agent_platforms')).to include('status' => 'skip', 'detail' => a_string_matching(%r{https://puppetdb:8081: .* by default}))
        clean_server
      end

      it 'lists the agents on a platform the major has no packages for, by platform' do
        nodes([
                os_fact('web01.example.com', 'CentOS', '7'),
                os_fact('db02.example.com', 'RedHat', '7'),
                os_fact('db01.example.com', 'RedHat', '7'),
                os_fact('old.example.com', 'Debian', '11', family: 'Debian'),
                os_fact('lambda.example.com', 'Amazon', '2'),
                os_fact('build.example.com', 'Ubuntu', '25.04', family: 'Debian'),
                os_fact('fedora.example.com', 'Fedora', '42'),
                os_fact('new01.example.com', 'Debian', '12', family: 'Debian'),
                os_fact('new02.example.com', 'Rocky', '9'),
                os_fact('new03.example.com', 'Ubuntu', '24.04', family: 'Debian'),
                os_fact('new04.example.com', 'Amazon', '2023'),
                os_fact('win01.example.com', 'windows', '2022', family: 'windows'),
              ])
        result = fleet_task
        expect(check(result, 'agent_platforms')).to include(
          'status' => 'warn',
          'detail' => a_string_matching(/\A7 agents of the 12 in OpenVoxDB are on a platform with no OpenVox 9 packages\./),
          'items' => [
            'Amazon 2: 1 agent (lambda.example.com)',
            'CentOS 7: 1 agent (web01.example.com)',
            'Debian 11: 1 agent (old.example.com)',
            'Fedora 42: 1 agent (fedora.example.com)',
            'RedHat 7: 2 agents (db01.example.com, db02.example.com)',
            'Ubuntu 25.04: 1 agent (build.example.com)',
          ],
          'guide' => "#{guide}#before-you-upgrade"
        )
        expect(result.result['status']).to eq('warn')
        expect(run_shell("cat #{pdb_dir}/request")['stdout']).to start_with('GET /pdb/query/v4/facts/os ')
      end

      it 'names the first three agents of a platform and counts the rest' do
        nodes((1..12).map { |n| os_fact(format('el7-%02d.example.com', n), 'CentOS', '7') } + [os_fact('new.example.com', 'Rocky', '9')])
        expect(check(fleet_task, 'agent_platforms')).to include(
          'detail' => a_string_matching(/\A12 agents of the 13 /),
          'items' => ['CentOS 7: 12 agents (el7-01.example.com, el7-02.example.com, el7-03.example.com and 9 more)']
        )
      end

      it 'passes when every agent is on a platform the major has packages for' do
        nodes([os_fact('a.example.com', 'Rocky', '9'), os_fact('b.example.com', 'Debian', '12', family: 'Debian'), os_fact('c.example.com', 'Darwin', '24', family: 'Darwin')])
        result = fleet_task
        expect(check(result, 'agent_platforms')).to include('status' => 'pass', 'detail' => 'None of the 3 agents in OpenVoxDB is on a platform that OpenVox 9 has no packages for.')
        expect(result.result['status']).to eq('pass')
      end

      it 'makes this check only, and not the one of the installed version' do
        nodes([os_fact('a.example.com', 'Rocky', '9')])
        expect(fleet_task.result['checks'].map { |c| c['check'] }).to eq(['agent_platforms'])
        clean_server(version: '9.1.0-1')
        expect(fleet_task('ovox_major' => 9).result).to include('status' => 'pass', 'checks' => [])
        clean_server
      end

      it 'skips the check when OpenVoxDB refuses the request, and says what it answered' do
        write("#{pdb_dir}/status", "403 Forbidden\n")
        result = fleet_task
        expect(check(result, 'agent_platforms')).to include('status' => 'skip', 'detail' => a_string_matching(%r{Could not ask OpenVoxDB .* http://127\.0\.0\.1:18080 answered 403}))
        expect(result.result['status']).to eq('warn')
      end

      it 'skips the check when OpenVoxDB has no facts' do
        nodes([])
        expect(check(fleet_task, 'agent_platforms')).to include('status' => 'skip', 'detail' => a_string_matching(/has the os fact of no node/))
      end

      it 'asks the next OpenVoxDB in server_urls when the first does not answer' do
        write(pdb_conf, "[main]\nserver_urls = http://127.0.0.1:18079, http://127.0.0.1:18080/\n")
        nodes([os_fact('a.example.com', 'CentOS', '7')])
        expect(check(fleet_task, 'agent_platforms')).to include('status' => 'warn', 'items' => ['CentOS 7: 1 agent (a.example.com)'])
      end

      it 'skips the check when no OpenVoxDB answers' do
        write(pdb_conf, "[main]\nserver_urls = http://127.0.0.1:18079\n")
        expect(check(fleet_task, 'agent_platforms')).to include('status' => 'skip', 'detail' => a_string_matching(%r{Could not ask OpenVoxDB .* http://127\.0\.0\.1:18079: }))
      end

      it 'looks for puppetdb.conf where puppet says the configuration is' do
        write('/srv/conf/puppetdb.conf', "[main]\nserver_urls = http://127.0.0.1:18080\n")
        run_shell("rm -f #{pdb_conf}")
        write('/usr/local/sbin/puppet', "#!/bin/bash\nprintf 'confdir = /srv/conf\\n'\n")
        run_shell('chmod 0755 /usr/local/sbin/puppet')
        nodes([os_fact('a.example.com', 'Rocky', '9')])
        expect(check(fleet_task, 'agent_platforms')['status']).to eq('pass')
        run_shell('rm -rf /usr/local/sbin/puppet /srv/conf')
      end

      context 'over TLS' do
        before(:context) do
          container_ruby(<<~'RB', 'SSL' => ssl)
            require 'fileutils'
            require 'openssl'
            require 'socket'

            ssl, certname = ENV['SSL'], Socket.gethostname
            FileUtils.mkdir_p(["#{ssl}/certs", "#{ssl}/private_keys"])
            issue = lambda do |subject, key, issuer, issuer_key, serial, ca|
              cert = OpenSSL::X509::Certificate.new
              cert.version, cert.serial = 2, serial
              cert.subject    = OpenSSL::X509::Name.parse(subject)
              cert.issuer     = issuer ? issuer.subject : cert.subject
              cert.public_key = key
              cert.not_before = Time.now - 3600
              cert.not_after  = Time.now + 86_400
              factory = OpenSSL::X509::ExtensionFactory.new
              factory.subject_certificate = cert
              factory.issuer_certificate  = issuer || cert
              cert.add_extension(factory.create_extension('basicConstraints', ca ? 'CA:TRUE' : 'CA:FALSE', true))
              cert.add_extension(factory.create_extension('subjectAltName', "DNS:#{certname}")) unless ca
              cert.sign(issuer_key || key, OpenSSL::Digest.new('SHA256'))
              cert
            end
            ca_key   = OpenSSL::PKey::RSA.new(2048)
            ca       = issue.call('/CN=Puppet CA: fixture', ca_key, nil, nil, 1, true)
            host_key = OpenSSL::PKey::RSA.new(2048)
            host     = issue.call("/CN=#{certname}", host_key, ca, ca_key, 2, false)
            other    = issue.call('/CN=Another CA', OpenSSL::PKey::RSA.new(2048), nil, nil, 1, true)
            File.write("#{ssl}/certs/ca.pem", ca.to_pem)
            File.write("#{ssl}/certs/other-ca.pem", other.to_pem)
            File.write("#{ssl}/certs/#{certname}.pem", host.to_pem)
            File.write("#{ssl}/private_keys/#{certname}.pem", host_key.to_pem)
          RB
          start_pdb(18_081, tls: true)
          @hostname = container_ruby("require 'socket'\nprint Socket.gethostname")
        end

        before { write(pdb_conf, "[main]\nserver_urls = https://#{@hostname}:18081\n") }

        it "asks with the host's certificate, and trusts the CA the host trusts" do
          nodes([os_fact('a.example.com', 'CentOS', '7'), os_fact('b.example.com', 'Rocky', '9')])
          expect(check(fleet_task, 'agent_platforms')).to include('status' => 'warn', 'items' => ['CentOS 7: 1 agent (a.example.com)'])
          expect(run_shell("cat #{pdb_dir}/peer")['stdout']).to eq("/CN=#{@hostname}")
        end

        it 'skips the check when the certificate of OpenVoxDB is not from that CA' do
          run_shell("cd #{ssl}/certs && mv ca.pem right-ca.pem && cp other-ca.pem ca.pem")
          result = fleet_task
          run_shell("cd #{ssl}/certs && mv right-ca.pem ca.pem")
          expect(check(result, 'agent_platforms')).to include('status' => 'skip', 'detail' => a_string_matching(/Could not ask OpenVoxDB .*certificate verify failed/))
        end

        it 'skips the check when the host has no certificate to ask with' do
          run_shell("mv #{ssl}/private_keys #{ssl}/private_keys.away")
          result = fleet_task
          run_shell("mv #{ssl}/private_keys.away #{ssl}/private_keys")
          expect(check(result, 'agent_platforms')).to include('status' => 'skip', 'detail' => a_string_matching(/Could not ask OpenVoxDB /))
        end
      end
    end

    context 'on a node that is an agent only' do
      define_method(:agent_task) { |params = {}| task({ 'scope' => 'agent' }.merge(params)) }

      # An agent on the latest 8.x that names its server.
      define_method(:clean_agent) do |version: '8.26.1-1', package: 'openvox-agent', settings: "server = ovox.example.com\n"|
        reset
        package(package, version, files: ["#{agent_gems}/puppet-8.26.1.gemspec"])
        write(conf, "[main]\ncertname = agent01.example.com\n#{settings}")
        write("#{agent_gems}/puppet-8.26.1.gemspec", "# packaged\n")
      end

      # debian:12, rocky and the two Ubuntu releases of the matrix all have
      # OpenVox 9 agent packages.
      context 'with nothing to review' do
        before(:context) { clean_agent }

        let(:result) { agent_task }

        it 'reports the agent package, and checks an upgrade to the next major' do
          expect(result.exit_code).to eq(0)
          expect(result.result).to include('status' => 'pass', 'package' => 'openvox-agent', 'installed_version' => '8.26.1-1', 'ovox_major' => 9)
        end

        it 'makes the four checks of an agent, and none of a server' do
          expect(result.result['checks'].map { |c| c['check'] }).to eq(%w[agent_packages server_setting removed_settings agent_gems])
          expect(result.result['checks'].map { |c| c['status'] }.uniq).to eq(['pass'])
        end

        it 'says agent packages are built for the platform' do
          expect(check(result, 'agent_packages')).to include('detail' => a_string_matching(/\AOpenVox 9 agent packages are built for /), 'guide' => "#{guide}#before-you-upgrade")
        end

        it 'says what names the server' do
          expect(check(result, 'server_setting')).to include(
            'detail' => "server = ovox.example.com is set in [main] of #{conf}.",
            'guide' => "#{guide}#agents-no-longer-default-to-a-server-named-puppet"
          )
        end
      end

      it 'reports not_installed on a host without the agent package' do
        reset
        package('openvox-server', '8.13.0-1')
        expect(agent_task.result).to include('status' => 'not_installed', 'package' => nil, 'checks' => [])
      end

      it 'checks the agent of a host that is a server too' do
        clean_agent
        package('openvox-server', '8.13.0-1')
        expect(agent_task.result).to include('package' => 'openvox-agent', 'installed_version' => '8.26.1-1')
      end

      context 'how the agent finds its server' do
        it 'fails an agent that nothing tells which server to contact' do
          clean_agent(settings: "ca_server = ca.example.com\n\n[server]\nserver = not-for-the-agent.example.com\n")
          result = agent_task
          expect(check(result, 'server_setting')).to include(
            'status' => 'fail',
            'detail' => a_string_matching(/sets neither server nor server_list, .* a host named puppet\. OpenVox 9 has no default, and the agent fails\..*puppet config set server <NAME> --section main/)
          )
          expect(result.result['status']).to eq('fail')
        end

        it 'does not take an empty server for one' do
          clean_agent(settings: "server =\n")
          expect(check(agent_task, 'server_setting')['status']).to eq('fail')
          clean_agent(settings: "server = \"\"\n")
          expect(check(agent_task, 'server_setting')['status']).to eq('fail')
        end

        it 'reads a value in quotes as Puppet does, without them' do
          clean_agent(settings: "use_srv_records = \"true\"\n")
          expect(check(agent_task, 'server_setting')).to include('status' => 'pass', 'detail' => a_string_matching(/DNS SRV records/))
          clean_agent(settings: "use_srv_records = 'false'\n")
          expect(check(agent_task, 'server_setting')['status']).to eq('fail')
          clean_agent(settings: "server = 'ovox.example.com'\n")
          expect(check(agent_task, 'server_setting')['detail']).to eq("server = ovox.example.com is set in [main] of #{conf}.")
        end

        it 'passes with server_list' do
          clean_agent(settings: "server_list = a.example.com:8140,b.example.com:8140\n")
          expect(check(agent_task, 'server_setting')).to include('status' => 'pass', 'detail' => "server_list = a.example.com:8140,b.example.com:8140 is set in [main] of #{conf}.")
        end

        it 'passes with SRV records in use, and not with use_srv_records = false' do
          clean_agent(settings: "use_srv_records = true\nsrv_domain = example.com\n")
          expect(check(agent_task, 'server_setting')).to include('status' => 'pass', 'detail' => a_string_matching(/DNS SRV records/))
          clean_agent(settings: "use_srv_records = false\n")
          expect(check(agent_task, 'server_setting')['status']).to eq('fail')
        end

        it 'reads [agent] before [main]' do
          clean_agent(settings: "server = main.example.com\n\n[agent]\nserver = agent.example.com\n")
          expect(check(agent_task, 'server_setting')['detail']).to eq("server = agent.example.com is set in [agent] of #{conf}.")
        end

        it 'skips the check, and the one of the removed settings, without a puppet.conf' do
          clean_agent
          run_shell("rm -f #{conf}")
          result = agent_task
          expect(check(result, 'server_setting')).to include('status' => 'skip', 'detail' => "Could not read #{conf}.")
          expect(check(result, 'removed_settings')['status']).to eq('skip')
          expect(result.result['status']).to eq('warn')
        end
      end

      it 'finds the removed settings and the added gems of an agent, as on a server' do
        clean_agent(settings: "server = ovox.example.com\npluginsync = true\n")
        write("#{agent_gems}/hiera-eyaml-4.2.0.gemspec", "# added\n")
        result = agent_task
        expect(check(result, 'removed_settings')).to include('status' => 'warn', 'items' => ['pluginsync in [main], line 4'])
        expect(check(result, 'agent_gems')).to include('status' => 'warn', 'items' => ['hiera-eyaml-4.2.0'])
        expect(result.result['status']).to eq('warn')
      end

      it 'has nothing to check on an agent already on the target' do
        clean_agent(version: '9.1.0-1')
        result = agent_task('ovox_major' => 9)
        expect(result.result).to include('status' => 'pass', 'package' => 'openvox-agent')
        expect(result.result['checks'].map { |c| c['check'] }).to eq(['installed_version'])
      end

      it 'fails, with one check, on an agent two majors behind' do
        clean_agent(version: '7.34.0-1', package: 'puppet-agent')
        result = agent_task('ovox_major' => 9)
        expect(result.result).to include('status' => 'fail', 'package' => 'puppet-agent')
        expect(result.result['checks']).to match(
          [a_hash_including('check' => 'installed_version', 'status' => 'fail', 'detail' => a_string_matching(/these checks are for an agent on 8\. Upgrade to the latest 8\.x first/))]
        )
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

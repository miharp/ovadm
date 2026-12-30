# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'ovadm::precheck task' do
  it 'returns a status field and a checks array' do
    result = run_bolt_task('ovadm::precheck', {})
    expect(result.exit_code).to eq(0)
    data = result.result
    expect(data).to include('status', 'checks')
    expect(data['checks']).to be_an(Array)
    expect(data['checks']).not_to be_empty
  end

  it 'includes the expected check names' do
    result = run_bolt_task('ovadm::precheck', {})
    names = result.result['checks'].map { |c| c['check'] }
    expect(names).to eq(%w[os_family server_packages java port_8140 firewall ntp memory])
  end

  it 'checks only the OS family and time sync on an agent host' do
    result = run_bolt_task('ovadm::precheck', { 'role' => 'agent' })
    expect(result.exit_code).to eq(0)
    names = result.result['checks'].map { |c| c['check'] }
    expect(names).to eq(%w[os_family ntp])
    expect(%w[pass warn]).to include(result.result['status'])
  end

  it 'each check has a status and detail field' do
    result = run_bolt_task('ovadm::precheck', {})
    result.result['checks'].each do |c|
      expect(c).to include('check', 'status', 'detail')
      expect(%w[pass fail warn]).to include(c['status'])
    end
  end

  it 'passes the os_family check on a supported platform' do
    result = run_bolt_task('ovadm::precheck', {})
    os_check = result.result['checks'].find { |c| c['check'] == 'os_family' }
    expect(os_check['status']).to eq('pass')
  end

  context 'packages for the platform' do
    def packages_check(params = {})
      run_bolt_task('ovadm::precheck', params).result['checks'].find { |c| c['check'] == 'server_packages' }
    end

    # Runs the task as on another platform, and puts os-release back.
    def as_platform(os_release, params)
      run_shell("cp -p /etc/os-release /root/os-release.orig && cat > /etc/os-release <<'OS'\n#{os_release}OS\n")
      run_bolt_task('ovadm::precheck', params).result
    ensure
      run_shell('if [ -f /root/os-release.orig ]; then cat /root/os-release.orig > /etc/os-release && rm -f /root/os-release.orig; fi')
    end

    it 'is not checked without a target major version' do
      expect(packages_check).to include('status' => 'pass', 'detail' => 'no target major version given, so not checked')
    end

    it 'is not checked for a major ovadm has no list for' do
      expect(packages_check('ovox_major' => 8)).to include('status' => 'pass', 'detail' => a_string_matching(/no list of the platforms without OpenVox Server 8 packages/))
    end

    it 'fails on a platform with no OpenVox Server packages for the major, and passes on the rest' do
      # debian:12 is in the matrix, and has no OpenVox Server 9 packages.
      debian12 = run_shell('. /etc/os-release; echo "$ID $VERSION_ID"')['stdout'].strip == 'debian 12'
      result = run_bolt_task('ovadm::precheck', 'ovox_major' => 9).result
      check = result['checks'].find { |c| c['check'] == 'server_packages' }
      if debian12
        expect(check).to include('status' => 'fail', 'detail' => 'No OpenVox Server 9 packages are built for Debian GNU/Linux 12 (bookworm). ' \
                                                                 'Use a supported platform, or install OpenVox 8 by passing ovox_version or ovox_server_version')
        expect(result['status']).to eq('fail')
        upgrade = run_bolt_task('ovadm::precheck', 'ovox_major' => 9, 'upgrade' => true).result['checks'].find { |c| c['check'] == 'server_packages' }
        expect(upgrade).to include('status' => 'fail', 'detail' => 'No OpenVox Server 9 packages are built for Debian GNU/Linux 12 (bookworm). Move the server to a supported platform first')
      else
        expect(check).to include('status' => 'pass', 'detail' => a_string_matching(/is not one of the platforms without OpenVox Server 9 packages/))
      end
    end

    it 'goes by the release of an Enterprise Linux rebuild, and by the whole release of Ubuntu' do
      centos7 = as_platform(%(NAME="CentOS Linux"\nVERSION_ID="7"\nID="centos"\nID_LIKE="rhel fedora"\nPRETTY_NAME="CentOS Linux 7 (Core)"\n), 'ovox_major' => 9)
      expect(centos7['checks'].find { |c| c['check'] == 'server_packages' }).to include(
        'status' => 'fail', 'detail' => 'No OpenVox Server 9 packages are built for CentOS Linux 7 (Core). ' \
                                        'Use a supported platform, or install OpenVox 8 by passing ovox_version or ovox_server_version'
      )
      expect(centos7['status']).to eq('fail')

      alma9 = as_platform(%(NAME="AlmaLinux"\nVERSION_ID="9.5"\nID="almalinux"\nID_LIKE="rhel centos fedora"\nPRETTY_NAME="AlmaLinux 9.5 (Teal Serval)"\n), 'ovox_major' => 9)
      expect(alma9['checks'].find { |c| c['check'] == 'server_packages' }['status']).to eq('pass')

      ubuntu2504 = as_platform(%(NAME="Ubuntu"\nVERSION_ID="25.04"\nID=ubuntu\nID_LIKE=debian\nPRETTY_NAME="Ubuntu 25.04"\n), 'ovox_major' => 9)
      expect(ubuntu2504['checks'].find { |c| c['check'] == 'server_packages' }['status']).to eq('fail')

      ubuntu2404 = as_platform(%(NAME="Ubuntu"\nVERSION_ID="24.04"\nID=ubuntu\nID_LIKE=debian\nPRETTY_NAME="Ubuntu 24.04.1 LTS"\n), 'ovox_major' => 9)
      expect(ubuntu2404['checks'].find { |c| c['check'] == 'server_packages' }['status']).to eq('pass')
    end

    it 'is not made on an agent host' do
      names = run_bolt_task('ovadm::precheck', 'role' => 'agent', 'ovox_major' => 9).result['checks'].map { |c| c['check'] }
      expect(names).not_to include('server_packages')
    end
  end

  it 'never fails the firewall check — a closed 8140 is a warning, not a blocker' do
    result = run_bolt_task('ovadm::precheck', {})
    fw_check = result.result['checks'].find { |c| c['check'] == 'firewall' }
    expect(%w[pass warn]).to include(fw_check['status'])
  end

  it 'never fails the java check for a host about to be upgraded' do
    result = run_bolt_task('ovadm::precheck', 'upgrade' => true)
    java_check = result.result['checks'].find { |c| c['check'] == 'java' }
    expect(%w[pass warn]).to include(java_check['status'])
  end

  it 'leaves the system java alone for a host about to get OpenVox 9, whose launcher picks its own' do
    result = run_bolt_task('ovadm::precheck', 'ovox_major' => 9)
    java_check = result.result['checks'].find { |c| c['check'] == 'java' }
    expect(java_check['status']).to eq('pass')
    expect(java_check['detail']).to match(/picks its Java through a launcher/)
  end

  describe 'the memory check' do
    def memory_check(result)
      result.result['checks'].find { |c| c['check'] == 'memory' }
    end

    def defaults_file
      run_shell('test -f /etc/debian_version && echo /etc/default/puppetserver || echo /etc/sysconfig/puppetserver')['stdout'].strip
    end

    # Runs the precheck with JAVA_ARGS set in the service's defaults file,
    # putting back whatever was there before.
    def precheck_with_java_args(java_args)
      file = defaults_file
      run_shell("mkdir -p #{File.dirname(file)}; if [ -e #{file} ]; then cp -p #{file} #{file}.ovadm-spec; fi; " \
                "echo 'JAVA_ARGS=\"#{java_args}\"' > #{file}")
      run_bolt_task('ovadm::precheck', {})
    ensure
      run_shell("if [ -e #{file}.ovadm-spec ]; then mv #{file}.ovadm-spec #{file}; else rm -f #{file}; fi")
    end

    it 'passes with the heap OpenVox Server ships' do
      check = memory_check(run_bolt_task('ovadm::precheck', {}))
      expect(check['status']).to eq('pass')
      expect(check['detail']).to match(/2048 MB heap/)
    end

    it 'fails when the configured heap needs more memory than the host has' do
      result = precheck_with_java_args('-Xms4096g -Xmx4096g')
      expect(result.result['status']).to eq('fail')
      expect(memory_check(result)['detail']).to match(/refuses to start with the 4194304 MB heap \(-Xmx4096g\)/)
    end

    it 'goes by the last -Xmx, as the JVM does' do
      check = memory_check(precheck_with_java_args('-Xmx4096g -Xms512m -Xmx512m'))
      expect(check['status']).to eq('pass')
      expect(check['detail']).to match(/512 MB heap \(-Xmx512m\)/)
    end
  end
end

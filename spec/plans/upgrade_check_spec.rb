# frozen_string_literal: true

require_relative 'spec_helper'

describe 'ovadm::upgrade_check' do
  let(:server)   { 'ovox.example.com' }
  let(:compiler) { 'compiler01.example.com' }
  let(:agent)    { 'agent01.example.com' }
  let(:guide)    { 'https://docs.openvoxproject.org/openvox/9.x/upgrade_major.html' }

  def a_check(name, status, detail, items: [], anchor: 'before-you-upgrade')
    { 'check' => name, 'status' => status, 'detail' => detail, 'items' => items, 'guide' => "#{guide}##{anchor}" }
  end

  def task_result(checks, status: 'warn')
    { 'status' => status, 'package' => 'openvox-server', 'installed_version' => '8.13.0-1', 'ovox_major' => 9,
      'platform' => 'Ubuntu 24.04.1 LTS', 'checks' => checks }
  end

  # What the task reports of the host itself.
  let(:mixed) do
    task_result(
      [
        a_check('server_packages', 'pass', 'OpenVox Server 9 packages are built for Ubuntu 24.04.1 LTS.'),
        a_check('removed_settings', 'warn', '/etc/puppetlabs/puppet/puppet.conf sets 1 setting that OpenVox 9 removes.',
                items: ['pluginsync in [main], line 3'], anchor: 'removed-settings'),
        a_check('deprecation_warnings', 'skip', 'Could not read /var/log/puppetlabs/puppetserver/puppetserver.log.'),
        a_check('agent_gems', 'pass', "No gems added to the agent's Ruby.", anchor: 'reinstall-gems-added-to-the-agents-ruby'),
      ]
    )
  end

  # What it reports of the code in the environments.
  let(:code) do
    task_result(
      [
        a_check('module_metadata', 'warn', '1 module of 40 in 2 environments has a metadata.json that does not admit OpenVox 9.',
                items: ['puppetlabs-apt 9.4.0: puppet >= 7.0.0 < 9.0.0 (production, staging)'], anchor: 'test-then-upgrade'),
        a_check('ruby_code', 'info', 'None of the known patterns in 212 Ruby files.', anchor: 'review-ruby-code-for-ruby-40'),
      ]
    )
  end

  # What it reports of the agents OpenVoxDB knows.
  let(:fleet) do
    task_result(
      [
        a_check('agent_platforms', 'warn', '2 agents of the 40 in OpenVoxDB are on a platform with no OpenVox 9 packages.',
                items: ['CentOS 7: 2 agents (old01.example.com, old02.example.com)']),
      ]
    )
  end

  # What it reports on a node that is an agent only.
  let(:on_agent) do
    task_result(
      [
        a_check('agent_packages', 'pass', 'OpenVox 9 agent packages are built for Ubuntu 24.04.1 LTS.'),
        a_check('server_setting', 'fail', '/etc/puppetlabs/puppet/puppet.conf sets neither server nor server_list.',
                anchor: 'agents-no-longer-default-to-a-server-named-puppet'),
      ],
      status: 'fail'
    ).merge('package' => 'openvox-agent', 'installed_version' => '8.26.1-1')
  end

  # The task is run three times on the server, and told apart by its scope.
  def stub_task(host: mixed, in_code: code, in_fleet: fleet, params: {})
    allow_task('ovadm::upgrade_check').with_params(params.merge('scope' => 'host')).always_return(host)
    allow_task('ovadm::upgrade_check').with_params(params.merge('scope' => 'code')).always_return(in_code)
    allow_task('ovadm::upgrade_check').with_params(params.merge('scope' => 'fleet')).always_return(in_fleet)
  end

  it 'checks the host, the code and the agents in OpenVoxDB, and returns what the task reported of each' do
    expect_task('ovadm::upgrade_check').with_targets([server]).with_params({ 'scope' => 'host' }).be_called_times(1).always_return(mixed)
    expect_task('ovadm::upgrade_check').with_targets([server]).with_params({ 'scope' => 'code' }).be_called_times(1).always_return(code)
    expect_task('ovadm::upgrade_check').with_targets([server]).with_params({ 'scope' => 'fleet' }).be_called_times(1).always_return(fleet)

    result = run_plan('ovadm::upgrade_check', { 'server_host' => server })
    expect(result).to be_ok
    expect(result.value.keys).to contain_exactly('ovadm_version', 'upgrade_check', 'code_check', 'fleet_check', 'agent_check')
    expect(result.value['upgrade_check'].first.value['checks'].length).to eq(4)
    expect(result.value['code_check'].first.value['checks'].length).to eq(2)
    expect(result.value['fleet_check'].first.value['checks'].length).to eq(1)
    expect(result.value['agent_check']).to be_nil
  end

  it 'checks the compilers too, and scans the code and asks OpenVoxDB on the server only' do
    expect_task('ovadm::upgrade_check').with_targets([server, compiler]).with_params({ 'scope' => 'host' }).always_return(mixed)
    expect_task('ovadm::upgrade_check').with_targets([server]).with_params({ 'scope' => 'code' }).always_return(code)
    expect_task('ovadm::upgrade_check').with_targets([server]).with_params({ 'scope' => 'fleet' }).always_return(fleet)
    expect_out_message.with_params("=== #{server}: openvox-server 8.13.0-1 to OpenVox 9 ===")
    expect_out_message.with_params("=== #{compiler}: openvox-server 8.13.0-1 to OpenVox 9 ===")
    expect_out_message.with_params('  ! module_metadata: 1 module of 40 in 2 environments has a metadata.json that does not admit OpenVox 9.').be_called_times(1)
    expect_out_message.with_params('  ! agent_platforms: 2 agents of the 40 in OpenVoxDB are on a platform with no OpenVox 9 packages.').be_called_times(1)

    expect(run_plan('ovadm::upgrade_check', { 'server_host' => server, 'compiler_hosts' => [compiler] })).to be_ok
  end

  it 'does not scan the code with skip_code_scan' do
    expect_task('ovadm::upgrade_check').with_params({ 'scope' => 'host' }).be_called_times(1).always_return(mixed)
    expect_task('ovadm::upgrade_check').with_params({ 'scope' => 'code' }).not_be_called
    allow_task('ovadm::upgrade_check').with_params({ 'scope' => 'fleet' }).always_return(fleet)
    expect_out_message.with_params('  2 to review, 1 skipped, 2 passed')

    result = run_plan('ovadm::upgrade_check', { 'server_host' => server, 'skip_code_scan' => true })
    expect(result).to be_ok
    expect(result.value['code_check']).to be_nil
  end

  it 'passes the major on when one is given' do
    expect_task('ovadm::upgrade_check').with_params({ 'ovox_major' => 9, 'scope' => 'host' }).always_return(mixed)
    expect_task('ovadm::upgrade_check').with_params({ 'ovox_major' => 9, 'scope' => 'code' }).always_return(code)
    expect_task('ovadm::upgrade_check').with_params({ 'ovox_major' => 9, 'scope' => 'fleet' }).always_return(fleet)

    expect(run_plan('ovadm::upgrade_check', { 'server_host' => server, 'ovox_major' => 9 })).to be_ok
  end

  context 'with agent_hosts' do
    it 'checks each agent as an agent, and prints its report' do
      stub_task
      expect_task('ovadm::upgrade_check').with_targets([agent]).with_params({ 'scope' => 'agent', '_catch_errors' => true }).be_called_times(1).always_return(on_agent)
      expect_out_message.with_params("=== #{agent}: openvox-agent 8.26.1-1 to OpenVox 9 ===")
      expect_out_message.with_params('  ✓ agent_packages: OpenVox 9 agent packages are built for Ubuntu 24.04.1 LTS.')
      expect_out_message.with_params('  ✗ server_setting: /etc/puppetlabs/puppet/puppet.conf sets neither server nor server_list.')
      expect_out_message.with_params("      See #{guide}#agents-no-longer-default-to-a-server-named-puppet")
      expect_out_message.with_params('  1 failed, 1 passed')

      result = run_plan('ovadm::upgrade_check', { 'server_host' => server, 'agent_hosts' => [agent] })
      expect(result).to be_ok
      expect(result.value['agent_check'].first.value['status']).to eq('fail')
    end

    it 'keeps the code and the OpenVoxDB checks out of an agent report' do
      stub_task
      allow_task('ovadm::upgrade_check').with_params({ 'scope' => 'agent', '_catch_errors' => true }).always_return(on_agent)
      expect_out_message.with_params('  ! agent_platforms: 2 agents of the 40 in OpenVoxDB are on a platform with no OpenVox 9 packages.').be_called_times(1)
      expect_out_message.with_params('  3 to review, 1 skipped, 2 passed, 1 for information').be_called_times(1)

      expect(run_plan('ovadm::upgrade_check', { 'server_host' => server, 'agent_hosts' => [agent] })).to be_ok
    end

    it 'says so when the agent is not installed' do
      absent = { 'status' => 'not_installed', 'package' => nil, 'installed_version' => nil, 'ovox_major' => nil, 'platform' => nil, 'checks' => [] }
      stub_task
      allow_task('ovadm::upgrade_check').with_params({ 'scope' => 'agent', '_catch_errors' => true }).always_return(absent)
      expect_out_message.with_params("=== #{agent} ===")
      expect_out_message.with_params('  ✗ The OpenVox agent is not installed')

      expect(run_plan('ovadm::upgrade_check', { 'server_host' => server, 'agent_hosts' => [agent] })).to be_ok
    end

    it 'reports an agent that could not be checked and carries on' do
      stub_task
      allow_task('ovadm::upgrade_check').with_params({ 'scope' => 'agent', '_catch_errors' => true }).error_with('kind' => 'puppetlabs.tasks/connect-error', 'msg' => 'Failed to connect to agent01.example.com')
      expect_out_message.with_params("=== #{agent} ===")
      expect_out_message.with_params('  ✗ Could not be checked: Failed to connect to agent01.example.com')
      expect_out_message.with_params("=== #{server}: openvox-server 8.13.0-1 to OpenVox 9 ===")

      result = run_plan('ovadm::upgrade_check', { 'server_host' => server, 'agent_hosts' => [agent] })
      expect(result).to be_ok
      expect(result.value['agent_check'].first).not_to be_ok
    end
  end

  it 'does not take a major ovadm cannot upgrade to' do
    result = run_plan('ovadm::upgrade_check', { 'server_host' => server, 'ovox_major' => 8 })
    expect(result).not_to be_ok
  end

  it 'prints each check with its mark, the code after the host' do
    stub_task
    expect_out_message.with_params('  ✓ server_packages: OpenVox Server 9 packages are built for Ubuntu 24.04.1 LTS.')
    expect_out_message.with_params('  ! removed_settings: /etc/puppetlabs/puppet/puppet.conf sets 1 setting that OpenVox 9 removes.')
    expect_out_message.with_params('  - deprecation_warnings: Could not read /var/log/puppetlabs/puppetserver/puppetserver.log.')
    expect_out_message.with_params('  ! module_metadata: 1 module of 40 in 2 environments has a metadata.json that does not admit OpenVox 9.')
    expect_out_message.with_params('  i ruby_code: None of the known patterns in 212 Ruby files.')
    expect_out_message.with_params('  ! agent_platforms: 2 agents of the 40 in OpenVoxDB are on a platform with no OpenVox 9 packages.')

    expect(run_plan('ovadm::upgrade_check', { 'server_host' => server })).to be_ok
  end

  it 'prints what a check found and where the guide explains it' do
    stub_task
    expect_out_message.with_params('      pluginsync in [main], line 3')
    expect_out_message.with_params("      See #{guide}#removed-settings")
    expect_out_message.with_params('      puppetlabs-apt 9.4.0: puppet >= 7.0.0 < 9.0.0 (production, staging)')
    expect_out_message.with_params('      CentOS 7: 2 agents (old01.example.com, old02.example.com)')
    expect_out_message.with_params("      See #{guide}#test-then-upgrade")

    expect(run_plan('ovadm::upgrade_check', { 'server_host' => server })).to be_ok
  end

  it 'links the guide for warnings and failures only' do
    # The one warning that links there is of the agents' platforms.
    stub_task
    expect_out_message.with_params("      See #{guide}#before-you-upgrade").be_called_times(1)
    expect_out_message.with_params("      See #{guide}#reinstall-gems-added-to-the-agents-ruby").be_called_times(0)
    expect_out_message.with_params("      See #{guide}#review-ruby-code-for-ruby-40").be_called_times(0)

    expect(run_plan('ovadm::upgrade_check', { 'server_host' => server })).to be_ok
  end

  it 'counts the results of all three, the worst first' do
    stub_task
    expect_out_message.with_params('  3 to review, 1 skipped, 2 passed, 1 for information')

    expect(run_plan('ovadm::upgrade_check', { 'server_host' => server })).to be_ok
  end

  it 'marks a failed check and does not fail the plan for it' do
    failed = task_result(
      [a_check('server_packages', 'fail', 'No OpenVox Server 9 packages are built for Debian GNU/Linux 12 (bookworm).')], status: 'fail'
    )
    stub_task(host: failed, in_code: task_result([], status: 'pass'), in_fleet: task_result([], status: 'pass'))
    expect_out_message.with_params('  ✗ server_packages: No OpenVox Server 9 packages are built for Debian GNU/Linux 12 (bookworm).')
    expect_out_message.with_params("      See #{guide}#before-you-upgrade")
    expect_out_message.with_params('  1 failed')

    result = run_plan('ovadm::upgrade_check', { 'server_host' => server })
    expect(result).to be_ok
    expect(result.value['upgrade_check'].first.value['status']).to eq('fail')
  end

  it 'says so when OpenVox Server is not installed' do
    absent = { 'status' => 'not_installed', 'package' => nil, 'installed_version' => nil, 'ovox_major' => nil, 'platform' => nil, 'checks' => [] }
    stub_task(host: absent, in_code: absent, in_fleet: absent)
    expect_out_message.with_params("=== #{server} ===")
    expect_out_message.with_params('  ✗ OpenVox Server is not installed')

    expect(run_plan('ovadm::upgrade_check', { 'server_host' => server })).to be_ok
  end

  it 'stops when the task has no checks for the major' do
    expect_task('ovadm::upgrade_check').error_with('kind' => 'ovadm/upgrade-check', 'msg' => 'ovadm has no checks for an upgrade to OpenVox 10.')

    expect(run_plan('ovadm::upgrade_check', { 'server_host' => server })).not_to be_ok
  end
end

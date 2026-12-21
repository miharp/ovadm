# frozen_string_literal: true

require_relative 'spec_helper'

describe 'ovadm::upgrade_check' do
  let(:server)   { 'ovox.example.com' }
  let(:compiler) { 'compiler01.example.com' }
  let(:guide)    { 'https://docs.openvoxproject.org/openvox/9.x/upgrade_major.html' }

  def a_check(name, status, detail, items: [], anchor: 'before-you-upgrade')
    { 'check' => name, 'status' => status, 'detail' => detail, 'items' => items, 'guide' => "#{guide}##{anchor}" }
  end

  def task_result(checks, status: 'warn')
    { 'status' => status, 'package' => 'openvox-server', 'installed_version' => '8.13.0-1', 'ovox_major' => 9,
      'platform' => 'Ubuntu 24.04.1 LTS', 'checks' => checks }
  end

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

  it 'runs the task on the server and returns what it reported' do
    expect_task('ovadm::upgrade_check').with_targets([server]).with_params({}).always_return(mixed)

    result = run_plan('ovadm::upgrade_check', { 'server_host' => server })
    expect(result).to be_ok
    expect(result.value.keys).to contain_exactly('ovadm_version', 'upgrade_check')
    expect(result.value['upgrade_check'].first.value['checks'].length).to eq(4)
  end

  it 'checks the compilers too' do
    expect_task('ovadm::upgrade_check').with_targets([server, compiler]).always_return(mixed)
    expect_out_message.with_params("=== #{server}: openvox-server 8.13.0-1 to OpenVox 9 ===")
    expect_out_message.with_params("=== #{compiler}: openvox-server 8.13.0-1 to OpenVox 9 ===")

    expect(run_plan('ovadm::upgrade_check', { 'server_host' => server, 'compiler_hosts' => [compiler] })).to be_ok
  end

  it 'passes the major on when one is given' do
    expect_task('ovadm::upgrade_check').with_params({ 'ovox_major' => 9 }).always_return(mixed)

    expect(run_plan('ovadm::upgrade_check', { 'server_host' => server, 'ovox_major' => 9 })).to be_ok
  end

  it 'does not take a major ovadm cannot upgrade to' do
    result = run_plan('ovadm::upgrade_check', { 'server_host' => server, 'ovox_major' => 8 })
    expect(result).not_to be_ok
  end

  it 'prints each check with its mark' do
    allow_task('ovadm::upgrade_check').always_return(mixed)
    expect_out_message.with_params('  ✓ server_packages: OpenVox Server 9 packages are built for Ubuntu 24.04.1 LTS.')
    expect_out_message.with_params('  ! removed_settings: /etc/puppetlabs/puppet/puppet.conf sets 1 setting that OpenVox 9 removes.')
    expect_out_message.with_params('  - deprecation_warnings: Could not read /var/log/puppetlabs/puppetserver/puppetserver.log.')

    expect(run_plan('ovadm::upgrade_check', { 'server_host' => server })).to be_ok
  end

  it 'prints what a check found and where the guide explains it' do
    allow_task('ovadm::upgrade_check').always_return(mixed)
    expect_out_message.with_params('      pluginsync in [main], line 3')
    expect_out_message.with_params("      See #{guide}#removed-settings")

    expect(run_plan('ovadm::upgrade_check', { 'server_host' => server })).to be_ok
  end

  it 'links the guide for warnings and failures only' do
    allow_task('ovadm::upgrade_check').always_return(mixed)
    expect_out_message.with_params("      See #{guide}#before-you-upgrade").be_called_times(0)
    expect_out_message.with_params("      See #{guide}#reinstall-gems-added-to-the-agents-ruby").be_called_times(0)

    expect(run_plan('ovadm::upgrade_check', { 'server_host' => server })).to be_ok
  end

  it 'counts the results, the worst first' do
    allow_task('ovadm::upgrade_check').always_return(mixed)
    expect_out_message.with_params('  1 to review, 1 skipped, 2 passed')

    expect(run_plan('ovadm::upgrade_check', { 'server_host' => server })).to be_ok
  end

  it 'marks a failed check and does not fail the plan for it' do
    failed = task_result(
      [a_check('server_packages', 'fail', 'No OpenVox Server 9 packages are built for Debian GNU/Linux 12 (bookworm).')], status: 'fail'
    )
    allow_task('ovadm::upgrade_check').always_return(failed)
    expect_out_message.with_params('  ✗ server_packages: No OpenVox Server 9 packages are built for Debian GNU/Linux 12 (bookworm).')
    expect_out_message.with_params("      See #{guide}#before-you-upgrade")
    expect_out_message.with_params('  1 failed')

    result = run_plan('ovadm::upgrade_check', { 'server_host' => server })
    expect(result).to be_ok
    expect(result.value['upgrade_check'].first.value['status']).to eq('fail')
  end

  it 'says so when OpenVox Server is not installed' do
    allow_task('ovadm::upgrade_check').always_return(
      { 'status' => 'not_installed', 'package' => nil, 'installed_version' => nil, 'ovox_major' => nil, 'platform' => nil, 'checks' => [] }
    )
    expect_out_message.with_params("=== #{server} ===")
    expect_out_message.with_params('  ✗ OpenVox Server is not installed')

    expect(run_plan('ovadm::upgrade_check', { 'server_host' => server })).to be_ok
  end

  it 'stops when the task has no checks for the major' do
    expect_task('ovadm::upgrade_check').error_with('kind' => 'ovadm/upgrade-check', 'msg' => 'ovadm has no checks for an upgrade to OpenVox 10.')

    expect(run_plan('ovadm::upgrade_check', { 'server_host' => server })).not_to be_ok
  end
end

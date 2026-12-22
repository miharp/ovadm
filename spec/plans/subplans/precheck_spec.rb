# frozen_string_literal: true

require_relative '../spec_helper'

describe 'ovadm::subplans::precheck' do
  let(:params) { { 'server_host' => 'ovox.example.com' } }

  it 'succeeds when all checks pass' do
    allow_task('ovadm::precheck').always_return(
      'status' => 'pass',
      'checks' => [{ 'check' => 'java', 'status' => 'pass', 'detail' => 'Java 17 found' }]
    )
    result = run_plan('ovadm::subplans::precheck', params)
    expect(result).to be_ok
  end

  it 'fails the plan when precheck status is fail' do
    allow_task('ovadm::precheck').always_return(
      'status' => 'fail',
      'checks' => [{ 'check' => 'java', 'status' => 'fail', 'detail' => 'Java not found' }]
    )
    result = run_plan('ovadm::subplans::precheck', params)
    expect(result).not_to be_ok
    expect(result.value.message).to match(/Precheck failed/)
  end

  it 'fails the plan for one target of several, and names it' do
    allow_task('ovadm::precheck').return_for_targets(
      'ovox.example.com'       => { 'status' => 'pass', 'checks' => [{ 'check' => 'server_packages', 'status' => 'pass', 'detail' => 'ok' }] },
      'compiler01.example.com' => { 'status' => 'fail', 'checks' => [{ 'check' => 'server_packages', 'status' => 'fail', 'detail' => 'No OpenVox Server 9 packages' }] }
    )
    result = run_plan('ovadm::subplans::precheck', 'server_host' => ['ovox.example.com', ['compiler01.example.com']], 'upgrade' => true, 'ovox_major' => 9)
    expect(result).not_to be_ok
    expect(result.value.message).to eq('Precheck failed on compiler01.example.com: server_packages: No OpenVox Server 9 packages')
  end

  it 'succeeds and passes through warnings' do
    allow_task('ovadm::precheck').always_return(
      'status' => 'warn',
      'checks' => [
        { 'check' => 'ntp', 'status' => 'warn', 'detail' => 'NTP offset high' },
        { 'check' => 'java', 'status' => 'pass', 'detail' => 'Java 17 found' }
      ]
    )
    result = run_plan('ovadm::subplans::precheck', params)
    expect(result).to be_ok
  end

  it 'passes the target major to the task when given' do
    expect_task('ovadm::precheck')
      .with_params('upgrade' => false, 'ovox_major' => 9)
      .always_return('status' => 'pass', 'checks' => [])
    result = run_plan('ovadm::subplans::precheck', params.merge('ovox_major' => 9))
    expect(result).to be_ok
  end

  it 'tells the task the targets are agents when asked to' do
    expect_task('ovadm::precheck')
      .with_params('upgrade' => false, 'role' => 'agent')
      .always_return('status' => 'pass', 'checks' => [])
    result = run_plan('ovadm::subplans::precheck', params.merge('role' => 'agent'))
    expect(result).to be_ok
  end

  it 'leaves the target major out when it is not known' do
    expect_task('ovadm::precheck')
      .with_params('upgrade' => false)
      .always_return('status' => 'pass', 'checks' => [])
    result = run_plan('ovadm::subplans::precheck', params)
    expect(result).to be_ok
  end
end

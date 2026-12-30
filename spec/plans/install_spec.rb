# frozen_string_literal: true

require_relative 'spec_helper'

describe 'ovadm::install' do
  let(:server)   { 'ovox-server.example.com' }
  let(:compiler) { 'ovox-compiler01.example.com' }

  before(:each) do
    execute_no_plan
    allow_command('systemctl enable --now puppetserver').always_return('stdout' => '', 'stderr' => '')
    allow_task('ovadm::configure_compiler_ssl').always_return('status' => 'success')
    allow_task('ovadm::ca_setup').always_return('status' => 'created')
  end

  context 'Standard topology (no compiler_hosts)' do
    it 'runs precheck, install, configure, and waits for service' do
      expect_plan('ovadm::subplans::precheck').be_called_times(1)
      expect_plan('ovadm::subplans::install').be_called_times(1)
      expect_plan('ovadm::subplans::configure').be_called_times(1)
      expect_task('ovadm::set_csr_attributes').be_called_times(1).always_return('status' => 'success')
      expect_task('ovadm::ca_setup').be_called_times(1).with_params({})
      expect_task('ovadm::wait_until_service_ready').be_called_times(1)
      expect_task('ovadm::configure_ca_renewal').not_be_called

      result = run_plan('ovadm::install', { 'server_host' => server })
      expect(result).to be_ok
    end
  end

  context 'with an OpenVox version' do
    it 'prechecks for the major version it installs' do
      expect_plan('ovadm::subplans::precheck').with_params('server_host' => server, 'ovox_major' => 8).be_called_times(1)
      allow_plan('ovadm::subplans::install')
      allow_plan('ovadm::subplans::configure')
      allow_task('ovadm::set_csr_attributes').always_return('status' => 'success')
      allow_task('ovadm::wait_until_service_ready')

      result = run_plan('ovadm::install', { 'server_host' => server, 'ovox_server_version' => '8.19.0' })
      expect(result).to be_ok
    end

    it 'goes by ovox_version when only that is given' do
      expect_plan('ovadm::subplans::precheck').with_params('server_host' => server, 'ovox_major' => 8).be_called_times(1)
      allow_plan('ovadm::subplans::install')
      allow_plan('ovadm::subplans::configure')
      allow_task('ovadm::set_csr_attributes').always_return('status' => 'success')
      allow_task('ovadm::wait_until_service_ready')

      result = run_plan('ovadm::install', { 'server_host' => server, 'ovox_version' => '8.34.0' })
      expect(result).to be_ok
    end

    it 'prechecks for OpenVox 9 when no version is given' do
      expect_plan('ovadm::subplans::precheck').with_params('server_host' => server, 'ovox_major' => 9).be_called_times(1)
      allow_plan('ovadm::subplans::install')
      allow_plan('ovadm::subplans::configure')
      allow_task('ovadm::set_csr_attributes').always_return('status' => 'success')
      allow_task('ovadm::wait_until_service_ready')

      result = run_plan('ovadm::install', { 'server_host' => server })
      expect(result).to be_ok
    end
  end

  context 'with dns_alt_names' do
    it 'hands the alt names to ca setup' do
      expect_plan('ovadm::subplans::precheck').be_called_times(1)
      expect_plan('ovadm::subplans::install').be_called_times(1)
      expect_plan('ovadm::subplans::configure').be_called_times(1)
      expect_task('ovadm::set_csr_attributes').be_called_times(1).always_return('status' => 'success')
      expect_task('ovadm::ca_setup')
        .be_called_times(1)
        .with_params('subject_alt_names' => 'puppet,ovox-lb.example.com')
        .always_return('status' => 'created')
      expect_task('ovadm::wait_until_service_ready').be_called_times(1)

      result = run_plan('ovadm::install', {
        'server_host'   => server,
        'dns_alt_names' => ['puppet', 'ovox-lb.example.com']
      })
      expect(result).to be_ok
    end
  end

  context 'with an environment' do
    it 'hands it to configure, agent_install and cert_setup' do
      expect_plan('ovadm::subplans::precheck').be_called_times(2)
      expect_plan('ovadm::subplans::install').be_called_times(1)
      expect_plan('ovadm::subplans::configure')
        .with_params('server_host' => server, 'dns_alt_names' => nil, 'environment' => 'openvox9')
        .be_called_times(1)
      expect_task('ovadm::set_csr_attributes').be_called_times(1).always_return('status' => 'success')
      expect_task('ovadm::wait_until_service_ready').be_called_times(1)
      expect_plan('ovadm::subplans::agent_install')
        .with_params(
          'compiler_hosts'      => compiler,
          'server_fqdn'         => server,
          'ovox_version'        => nil,
          'ovox_server_version' => nil,
          'apt_base_url'        => nil,
          'yum_base_url'        => nil,
          'package_url'         => nil,
          'environment'         => 'openvox9',
        )
        .be_called_times(1)
      expect_plan('ovadm::subplans::cert_setup')
        .with_params('compiler_hosts' => compiler, 'server_host' => server, 'environment' => 'openvox9')
        .be_called_times(1)
      allow_command('hostname -f').always_return('stdout' => "#{server}\n", 'stderr' => '')

      result = run_plan('ovadm::install', {
        'server_host'    => server,
        'compiler_hosts' => compiler,
        'environment'    => 'openvox9'
      })
      expect(result).to be_ok
    end
  end

  context 'with enable_cert_auto_renewal' do
    it 'configures ca.conf before the service starts' do
      expect_plan('ovadm::subplans::precheck').be_called_times(1)
      expect_plan('ovadm::subplans::install').be_called_times(1)
      expect_plan('ovadm::subplans::configure').be_called_times(1)
      expect_task('ovadm::set_csr_attributes').be_called_times(1).always_return('status' => 'success')
      expect_task('ovadm::configure_ca_renewal')
        .be_called_times(1)
        .with_params('allow_auto_renewal' => true, 'auto_renewal_cert_ttl' => '90d')
        .always_return('status' => 'success')
      expect_task('ovadm::wait_until_service_ready').be_called_times(1)

      result = run_plan('ovadm::install', {
        'server_host'              => server,
        'enable_cert_auto_renewal' => true,
        'auto_renewal_cert_ttl'    => '90d'
      })
      expect(result).to be_ok
    end
  end

  context 'Large topology (with compiler_hosts)' do
    it 'adds precheck, agent_install, and cert_setup for compilers' do
      expect_plan('ovadm::subplans::precheck').be_called_times(2)
      expect_plan('ovadm::subplans::install').be_called_times(1)
      expect_plan('ovadm::subplans::configure').be_called_times(1)
      expect_task('ovadm::set_csr_attributes').be_called_times(1).always_return('status' => 'success')
      expect_task('ovadm::wait_until_service_ready').be_called_times(1)
      expect_plan('ovadm::subplans::agent_install').be_called_times(1)
      expect_plan('ovadm::subplans::cert_setup').be_called_times(1)
      expect_task('ovadm::configure_compiler_ssl').be_called_times(1)

      allow_command('hostname -f').always_return('stdout' => "#{server}\n", 'stderr' => '')

      result = run_plan('ovadm::install', {
        'server_host'    => server,
        'compiler_hosts' => compiler
      })
      expect(result).to be_ok
    end
  end
end

# frozen_string_literal: true

require_relative '../spec_helper'

describe 'ovadm::subplans::install' do
  let(:server) { 'ovox-server.example.com' }

  before(:each) do
    allow_task('ovadm::install_server').always_return('status' => 'success')
    allow_task('ovadm::configure_repo').always_return('status' => 'success')
  end

  it 'calls configure_repo and install_server' do
    expect_task('ovadm::configure_repo').be_called_times(1).always_return('status' => 'success')
    expect_task('ovadm::install_server').be_called_times(1)

    result = run_plan('ovadm::subplans::install', { 'server_host' => server })
    expect(result).to be_ok
  end

  it 'forwards apt_base_url to configure_repo when provided' do
    expect_task('ovadm::configure_repo')
      .with_params('ovox_major' => 9, 'apt_base_url' => 'https://packages.example.com/vox-apt')
      .always_return('status' => 'success')

    run_plan('ovadm::subplans::install', {
      'server_host'  => server,
      'apt_base_url' => 'https://packages.example.com/vox-apt',
    })
  end

  it 'forwards yum_base_url to configure_repo when provided' do
    expect_task('ovadm::configure_repo')
      .with_params('ovox_major' => 9, 'yum_base_url' => 'https://packages.example.com/vox-yum')
      .always_return('status' => 'success')

    run_plan('ovadm::subplans::install', {
      'server_host'  => server,
      'yum_base_url' => 'https://packages.example.com/vox-yum',
    })
  end

  it 'forwards both URL params to configure_repo when provided' do
    expect_task('ovadm::configure_repo')
      .with_params(
        'ovox_major'   => 9,
        'apt_base_url' => 'https://packages.example.com/vox-apt',
        'yum_base_url' => 'https://packages.example.com/vox-yum',
      )
      .always_return('status' => 'success')

    run_plan('ovadm::subplans::install', {
      'server_host'  => server,
      'apt_base_url' => 'https://packages.example.com/vox-apt',
      'yum_base_url' => 'https://packages.example.com/vox-yum',
    })
  end

  it 'sets up the OpenVox 9 repository when no version is given' do
    expect_task('ovadm::configure_repo').with_params('ovox_major' => 9).always_return('status' => 'success')

    run_plan('ovadm::subplans::install', { 'server_host' => server })
  end

  it 'sets up the repository of the major ovox_server_version names' do
    expect_task('ovadm::configure_repo').with_params('ovox_major' => 8).always_return('status' => 'success')

    run_plan('ovadm::subplans::install', { 'server_host' => server, 'ovox_server_version' => '8.19.0' })
  end

  it 'sets up the repository of the major ovox_version names' do
    expect_task('ovadm::configure_repo').with_params('ovox_major' => 8).always_return('status' => 'success')

    run_plan('ovadm::subplans::install', { 'server_host' => server, 'ovox_version' => '8.34.0' })
  end

  it 'still calls configure_repo and passes package_url to install_server when package_url is set' do
    expect_task('ovadm::configure_repo').be_called_times(1).always_return('status' => 'success')

    expect_task('ovadm::install_server')
      .with_params('package_url' => 'https://s3.example.com/openvox-server-9.0.0.rpm')
      .be_called_times(1)
      .always_return('status' => 'success')

    result = run_plan('ovadm::subplans::install', {
      'server_host' => server,
      'package_url' => 'https://s3.example.com/openvox-server-9.0.0.rpm',
    })
    expect(result).to be_ok
  end
end

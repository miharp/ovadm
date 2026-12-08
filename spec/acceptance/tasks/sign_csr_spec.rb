# frozen_string_literal: true

require 'spec_helper'
require_relative '../support/ca_fixture'

RSpec.describe 'ovadm::sign_csr task' do
  include CaFixture

  def sign(certname)
    run_bolt_task('ovadm::sign_csr', { 'certname' => certname })
  end

  context 'without puppetserver' do
    it 'returns not_installed' do
      result = sign('test.example.com')
      expect(result.exit_code).to eq(0)
      expect(result.result['status']).to eq('not_installed')
    end
  end

  # The CA's command line stands in for the real one. By the first letters
  # of the certname it answers as `puppetserver ca sign` does, and
  # `puppetserver ca list --certname <name> --format json` says what the CA
  # holds under the name. The answers are the ones OpenVox Server 8 gives.
  context 'with the CA command line' do
    before(:context) do
      link_agent_ruby
      run_shell(<<~'SH')
        set -e
        mkdir -p /opt/puppetlabs/bin /root/sign_csr
        cat > /opt/puppetlabs/bin/puppetserver <<'STUB'
        #!/bin/bash
        # puppetserver ca <action> --certname <name> [--format json]
        action="$2"; name="$4"
        echo "$action $name" >> /root/sign_csr/calls
        entry() { printf '{"name":"%s","state":"%s","subject_alt_names":[%s],"authorization_extensions":{%s}}' "$1" "$2" "$3" "$4"; }
        no_request() { printf 'Error:\n    No certificate request found for the following nodes when attempting to sign:\n      %s\n' "$name" >&2; exit 1; }
        refused() { printf 'Error:\n    Error encountered when attempting to sign the certificate request for the following nodes:\n      %s\n' "$name" >&2; exit 1; }
        if [ "$action" = sign ]; then
          case "$name" in
            new*) echo "Successfully signed certificate request for $name"; exit 0 ;;
            refused* | plain* | both*) refused ;;
            down*) printf 'Error:\n    Failed connecting to https://puppet:8140/puppet-ca/v1\n' >&2; exit 1 ;;
            *) no_request ;;
          esac
        fi
        case "$name" in
          auto*) printf '{"signed":[%s]}\n' "$(entry "$name" signed "\"DNS:$name\"" '')" ;;
          refused*) printf '{"requested":[%s]}\n' "$(entry "$name" requested "\"DNS:other.example.com\",\"DNS:$name\"" '"pp_cli_auth":"true"')" ;;
          plain*) printf '{"requested":[%s]}\n' "$(entry "$name" requested "\"DNS:$name\"" '')" ;;
          both*) printf '{"requested":[%s],"signed":[%s]}\n' "$(entry "$name" requested '' '')" "$(entry "$name" signed '' '')" ;;
          revoked*) printf '{"revoked":[%s]}\n' "$(entry "$name" revoked '' '')" ;;
          near*) printf '{"signed":[%s]}\n' "$(entry "x$name" signed '' '')" ;;
          text*) printf 'Signed Certificates:\n    %s       (SHA256)  AA:BB\n' "$name" ;;
          down*) printf 'Error:\n    Failed connecting to https://puppet:8140/puppet-ca/v1\n' >&2; exit 1 ;;
          *) printf '{"missing":["%s"]}\n' "$name"; exit 1 ;;
        esac
        STUB
        sed -i 's/^        //' /opt/puppetlabs/bin/puppetserver
        chmod 0755 /opt/puppetlabs/bin/puppetserver
      SH
    end

    after(:context) do
      run_shell('rm -rf /opt/puppetlabs/bin/puppetserver /root/sign_csr')
      unlink_agent_ruby
    end

    before(:each) { run_shell(': > /root/sign_csr/calls') }

    def calls
      run_shell('cat /root/sign_csr/calls')['stdout'].lines.map(&:strip)
    end

    it 'signs a waiting request and asks the CA nothing more' do
      result = sign('new01.example.com')
      expect(result.exit_code).to eq(0)
      expect(result.result).to eq('status' => 'signed', 'certname' => 'new01.example.com')
      expect(calls).to eq(['sign new01.example.com'])
    end

    it 'reports already_signed when the CA holds a signed certificate and no request' do
      result = sign('auto01.example.com')
      expect(result.exit_code).to eq(0)
      expect(result.result).to eq('status' => 'already_signed', 'certname' => 'auto01.example.com')
      expect(calls).to eq(['sign auto01.example.com', 'list auto01.example.com'])
    end

    it 'fails when the CA holds the request and would not sign it' do
      result = sign('refused01.example.com')
      expect(result.exit_code).to eq(1)
      expect(result.result).to include('status' => 'not_signed', 'certname' => 'refused01.example.com', 'state' => 'requested')
      expect(result.result['_error']).to include('kind' => 'ovadm/sign-csr')
      msg = result.result['_error']['msg']
      expect(msg).to include('The CA holds a request for refused01.example.com and did not sign it')
      expect(msg).to include('Error encountered when attempting to sign the certificate request for the following nodes: refused01.example.com.')
      expect(msg).to include('asks for the alternative names DNS:other.example.com and the authorization extensions pp_cli_auth.')
      expect(msg).to include('/var/log/puppetlabs/puppetserver/puppetserver.log')
    end

    it 'says nothing of what the request asks for when it asks for its own name only' do
      result = sign('plain01.example.com')
      expect(result.exit_code).to eq(1)
      expect(result.result).to include('state' => 'requested')
      expect(result.result['_error']['msg']).not_to include('asks for')
    end

    it 'fails when a request waits beside a signed certificate' do
      result = sign('both01.example.com')
      expect(result.exit_code).to eq(1)
      expect(result.result).to include('status' => 'not_signed', 'state' => 'requested')
    end

    it 'fails on a revoked certificate and says how to delete it' do
      result = sign('revoked01.example.com')
      expect(result.exit_code).to eq(1)
      expect(result.result).to include('status' => 'not_signed', 'state' => 'revoked')
      expect(result.result['_error']['msg']).to include('is revoked')
      expect(result.result['_error']['msg']).to include('puppetserver ca clean --certname revoked01.example.com')
    end

    it 'fails with the answer of the CA when it holds nothing under the name' do
      result = sign('gone01.example.com')
      expect(result.exit_code).to eq(1)
      expect(result.result).to include('status' => 'not_signed', 'state' => 'missing')
      expect(result.result['_error']['msg']).to eq('No certificate request found for the following nodes when attempting to sign: gone01.example.com')
    end

    it 'does not take a certificate of another name for this one' do
      result = sign('near01.example.com')
      expect(result.exit_code).to eq(1)
      expect(result.result['status']).to eq('not_signed')
      expect(result.result).not_to have_key('state')
    end

    it 'does not read a listing that is not JSON as a signed certificate' do
      result = sign('text01.example.com')
      expect(result.exit_code).to eq(1)
      expect(result.result['status']).to eq('not_signed')
    end

    it 'fails with the answer of the CA when the CA cannot be reached' do
      result = sign('down01.example.com')
      expect(result.exit_code).to eq(1)
      expect(result.result['status']).to eq('not_signed')
      expect(result.result).not_to have_key('state')
      expect(result.result['_error']['msg']).to eq('Failed connecting to https://puppet:8140/puppet-ca/v1')
    end

    ['--all', 'a.example.com,b.example.com', '../ca_key', 'new01 example'].each do |name|
      it "refuses #{name.inspect} without calling the CA" do
        result = sign(name)
        expect(result.exit_code).to eq(1)
        expect(result.result['_error']).to include('kind' => 'ovadm/sign-csr')
        expect(result.result['_error']['msg']).to include('is not a certname')
        expect(calls).to be_empty
      end
    end
  end
end

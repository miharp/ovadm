#!/bin/bash
# Sign a certificate request on the CA with `puppetserver ca sign`.
#
# When the CA does not sign, it is asked what it holds under the certname. A
# signed certificate with no request waiting is already_signed: the CA
# autosigned the request, or the host was enrolled before. Everything else
# is a failure: a request the CA holds and would not sign, a certificate it
# has revoked, or no trace of the name.
set -euo pipefail

export PATH="/opt/puppetlabs/bin:$PATH"

RUBY='/opt/puppetlabs/puppet/bin/ruby'

if ! command -v puppetserver >/dev/null 2>&1; then
  printf '{"status":"not_installed","error":"puppetserver not installed"}\n'
  exit 0
fi

if [ ! -x "$RUBY" ]; then
  printf '{"status":"not_signed","_error":{"kind":"ovadm/sign-csr","msg":"%s is missing. Nothing was signed."}}\n' "$RUBY"
  exit 1
fi

CERTNAME="${PT_certname}" "$RUBY" <<'RUBY'
require 'json'
require 'open3'

SERVER_LOG = '/var/log/puppetlabs/puppetserver/puppetserver.log'

certname = ENV.fetch('CERTNAME', '')

not_signed = lambda do |state, msg|
  result = { 'status' => 'not_signed', 'certname' => certname }
  result['state'] = state if state
  puts JSON.generate(result.merge('_error' => { 'kind' => 'ovadm/sign-csr', 'msg' => msg }))
  exit 1
end

# As the CA CLI takes them: no option, no list, no path.
unless certname.match?(/\A[A-Za-z0-9_][A-Za-z0-9._-]*\z/)
  not_signed.call(nil, "'#{certname}' is not a certname. Nothing was signed.")
end

output, status = Open3.capture2e('puppetserver', 'ca', 'sign', '--certname', certname)
if status.success?
  puts JSON.generate('status' => 'signed', 'certname' => certname)
  exit 0
end
answer = output.lines.map(&:strip).reject { |line| line.empty? || line == 'Error:' }.join(' ')
answer = "puppetserver ca sign exited #{status.exitstatus}" if answer.empty?

# What the CA holds under the name, by state: one JSON object, with a key
# for each state it has an entry in. The CLI matches the whole name. A
# listing that cannot be read leaves every state empty, so it never counts
# as a signed certificate.
listing, = Open3.capture3('puppetserver', 'ca', 'list', '--certname', certname, '--format', 'json')
held = begin
  parsed = JSON.parse(listing)
  parsed.is_a?(Hash) ? parsed : {}
rescue JSON::ParserError
  {}
end
entries = lambda do |state|
  Array(held[state]).select { |entry| entry.is_a?(Hash) && entry['name'] == certname }
end

requested = entries.call('requested').first
if requested
  # The CLI does not pass on why the CA refused; the server's log has it.
  # What the request asks for beyond the name is the usual reason.
  alt_names = Array(requested['subject_alt_names'] || requested['dns_alt_names']) - ["DNS:#{certname}"]
  extensions = requested['authorization_extensions'].is_a?(Hash) ? requested['authorization_extensions'].keys : []
  asks = []
  asks << "the alternative names #{alt_names.join(', ')}" unless alt_names.empty?
  asks << "the authorization extensions #{extensions.join(', ')}" unless extensions.empty?
  carries = asks.empty? ? '' : " The request asks for #{asks.join(' and ')}."
  not_signed.call('requested',
                  "The CA holds a request for #{certname} and did not sign it: #{answer}.#{carries} " \
                  "The CA's reason is in #{SERVER_LOG}.")
elsif entries.call('signed').any?
  puts JSON.generate('status' => 'already_signed', 'certname' => certname)
elsif entries.call('revoked').any?
  not_signed.call('revoked',
                  "The certificate the CA holds for #{certname} is revoked, and there is no request to sign. " \
                  "Delete it with `puppetserver ca clean --certname #{certname}`, then enroll the host again.")
else
  not_signed.call(Array(held['missing']).include?(certname) ? 'missing' : nil, answer)
end
RUBY

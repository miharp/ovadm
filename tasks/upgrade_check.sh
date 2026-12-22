#!/bin/bash
# Report what a major upgrade of OpenVox will need on this host: the
# settings, files and gems the upgrade guide tells an administrator to look
# at before moving to the next major version. Read-only. Nothing is installed,
# written or restarted; the package manager is asked what it knows, the files
# are read where they are, and OpenVoxDB is asked for a fact.
#
# The checks are data, keyed by the major version the server moves to (see
# UPGRADES below), so a later major adds an entry there.
set -euo pipefail

export PATH="/opt/puppetlabs/bin:$PATH"

RUBY='/opt/puppetlabs/puppet/bin/ruby'

# The checks are written in the agent's Ruby. A host without it has no
# OpenVox on it, and so nothing to check.
if [ ! -x "$RUBY" ]; then
  printf '{"status":"not_installed","package":null,"installed_version":null,"ovox_major":null,"platform":null,"checks":[]}\n'
  exit 0
fi

settings=''
if command -v puppet >/dev/null 2>&1; then
  settings=$(puppet config print config codedir environmentpath basemodulepath default_manifest disable_per_environment_manifest confdir route_file certname hostcert hostprivkey localcacert --section server 2>/dev/null || true)
fi

PUPPET_SETTINGS="$settings" OVOX_MAJOR="${PT_ovox_major:-}" SCOPE="${PT_scope:-all}" "$RUBY" <<'RUBY'
require 'json'
require 'open3'
require 'set'
require 'socket'

# What an upgrade to each major looks for. `from` is the major the checks
# are written for, `guide` the page each result links to. The platforms are
# named as /etc/os-release gives them: a family and its release.
UPGRADES = {
  9 => {
    from: 8,
    guide: 'https://docs.openvoxproject.org/openvox/9.x/upgrade_major.html',
    server_platforms: ['el 8', 'el 9', 'el 10', 'amazon 2023', 'fedora 43', 'fedora 44', 'sles 15', 'sles 16',
                       'debian 13', 'ubuntu 22.04', 'ubuntu 24.04', 'ubuntu 26.04'],
    no_server_platforms: ['el 7', 'amazon 2', 'fedora 42', 'debian 11', 'debian 12', 'ubuntu 25.04'],
    agent_platforms: ['el 8', 'el 9', 'el 10', 'amazon 2023', 'fedora 43', 'fedora 44', 'fedora 45', 'sles 15', 'sles 16',
                      'debian 12', 'debian 13', 'ubuntu 22.04', 'ubuntu 24.04', 'ubuntu 26.04'],
    no_agent_platforms: ['el 7', 'amazon 2', 'fedora 42', 'debian 11', 'ubuntu 25.04'],
    removed_settings: %w[configprint pluginsync data_binding_terminus environment_data_provider],
    reports_default: 'none',
    # An agent with no server named no longer contacts a host named puppet.
    server_default_removed: true,
    # Ruby the new major no longer runs as before, found by pattern in the
    # modules' lib directories. Each is `what` to print, where %s is what
    # the `match` on a line captured; a file that matches `unless_file`
    # anywhere is left alone.
    ruby_code: [
      { what: 'open with a pipe no longer runs a command',
        match: /(?:(?<![\w.])|Kernel\.)open\s*\(?\s*["']\s*\|/ },
      { what: 'requires %s, which no longer comes with the agent',
        match: %r{\A\s*require\s*\(?\s*["'](base64|multi_json|cgi(?:/(?!escape["'])[\w/]+)?)["']} },
      { what: 'Net::HTTP no longer sets a Content-Type for a request with a body, and this file sets none',
        match: /Net::HTTP(?:::(?:Post|Put|Patch)\.new|\.(?:post|put|patch)\s*\()/,
        unless_file: /content[-_]type/i },
    ],
    fact_code: [
      { what: 'this call is deprecated, use Facter::Core::Execution.execute or .which',
        match: /Facter::(?:Core::Execution\.exec|Util::Resolution\.(?:exec|which))\b/ },
      { what: 'time_limit and limit are deprecated, use timeout',
        match: /execut\w*\b.*(?<![\w:])(?::?time_limit|:?limit)\s*(?:=>|:(?!:))/ },
      { what: 'the ldapname option is removed, and the fact resolves to nothing',
        match: /:ldapname\b|\bldapname\s*(?:=>|:(?!:))/ },
    ],
  },
}.freeze

PACKAGES     = %w[openvox-agent openvox-server openvoxdb openvoxdb-termini].freeze
AUTH_CONF    = '/etc/puppetlabs/puppetserver/conf.d/auth.conf'
SERVER_LOG   = '/var/log/puppetlabs/puppetserver/puppetserver.log'
SERVER_CONFS = '/etc/puppetlabs/puppetserver/conf.d/*.conf'
SERVER_VAR   = '/opt/puppetlabs/server/data/puppetserver'
AGENT_GEMS   = '/opt/puppetlabs/puppet/lib/ruby/gems/*/specifications/*.gemspec'
SERVER_GEMS  = '/opt/puppetlabs/server/data/puppetserver/jruby-gems/specifications/*.gemspec'
REPORT_DAYS  = 7
MAX_MESSAGES = 20
MAX_ITEMS    = 100
PDB_TIMEOUT  = 60

# Where the OpenVoxDB terminus sends data when puppetdb.conf names no
# server_urls, or is not there.
PDB_DEFAULT_URL = 'https://puppetdb:8081'

def run(*cmd)
  out, _err, status = Open3.capture3(*cmd)
  [out.scrub, status.exitstatus]
rescue SystemCallError
  [nil, nil]
end

def command?(name)
  ENV.fetch('PATH', '').split(':').any? { |dir| File.executable?(File.join(dir, name)) }
end

def read_lines(path)
  File.readlines(path, encoding: 'UTF-8').map(&:scrub)
rescue SystemCallError
  nil
end

DEB = command?('dpkg-query')

# The installed version of a package, without the epoch, or nil.
def installed_version(pkg)
  out, code =
    if DEB
      run('dpkg-query', '-W', '-f=${Status}\t${Version}', pkg)
    else
      run('rpm', '-q', '--qf', 'install ok installed\t%{VERSION}-%{RELEASE}', pkg)
    end
  return nil unless code&.zero?

  status, version = out.strip.split("\t", 2)
  status == 'install ok installed' && version ? version : nil
end

def package_files(pkg)
  out, code = DEB ? run('dpkg-query', '-L', pkg) : run('rpm', '-ql', pkg)
  code&.zero? ? out.lines.map(&:strip).to_set : nil
end

# The major a version belongs to, whatever epoch and revision it carries.
def major(version)
  version.sub(/\A\d+:/, '').to_i
end

# Whether the repository's version is newer than the installed one, by the
# package manager's own rules, so 8.18.0-2 is newer than 8.18.0-1. dnf only
# lists a package that has an update.
def newer?(candidate, version)
  return true unless DEB

  _, code = run('dpkg', '--compare-versions', candidate, 'gt', version)
  code&.zero?
end

# What the configured repositories offer for each package, by name. On apt
# a package the query failed for, or that has no candidate, is false. A
# package with nothing newer has no entry on dnf and its own version on apt.
def candidates(pkgs)
  if DEB
    return nil unless command?('apt-cache')

    pkgs.each_with_object({}) do |pkg, memo|
      out, code = run('apt-cache', 'policy', pkg)
      candidate = code&.zero? ? out[/^\s*Candidate:\s*(\S+)/, 1] : nil
      memo[pkg] = candidate && candidate != '(none)' ? candidate : false
    end
  else
    return nil unless command?('dnf')

    out, code = run('timeout', '120', 'dnf', '-q', 'check-update', *pkgs)
    return nil unless [0, 100].include?(code)

    out.lines.each_with_object({}) do |line, memo|
      name, version = line.split
      pkg = pkgs.find { |p| name.to_s.start_with?("#{p}.") }
      memo[pkg] = version if pkg && version
    end
  end
end

# The family and release that name this platform in the lists above, and
# the name to print.
def platform
  os = (read_lines('/etc/os-release') || []).each_with_object({}) do |line, memo|
    key, value = line.strip.split('=', 2)
    memo[key] = value.delete(%q("')) if value
  end
  id      = os['ID'].to_s
  version = os['VERSION_ID'].to_s
  major   = version.split('.').first.to_s
  like    = os['ID_LIKE'].to_s.split
  key =
    case id
    when 'ubuntu' then "ubuntu #{version}"
    when 'debian' then "debian #{major}"
    when 'fedora' then "fedora #{major}"
    when 'amzn'   then "amazon #{major}"
    when 'sles', 'sled', 'sles_sap' then "sles #{major}"
    else
      %w[rhel centos rocky almalinux ol].include?(id) || like.include?('rhel') ? "el #{major}" : "#{id} #{version}".strip
    end
  [key, os['PRETTY_NAME'] || "#{id} #{version}".strip]
end

# The same name for a platform from the `os` fact of a node, and the name to
# print: "el 7" and "CentOS 7".
def fact_platform(os)
  name    = os['name'].to_s
  release = os['release'].is_a?(Hash) ? os['release'] : {}
  major   = release['major'].to_s
  key =
    case name.downcase
    when 'ubuntu' then "ubuntu #{major}"
    when 'debian' then "debian #{major}"
    when 'fedora' then "fedora #{major}"
    when 'amazon' then "amazon #{major}"
    when 'sles', 'sled', 'sles_sap' then "sles #{major}"
    else
      os['family'].to_s.casecmp?('redhat') ? "el #{major}" : "#{name.downcase} #{major}".strip
    end
  [key, "#{name} #{major}".strip]
end

# The `os` fact of every active node, from the first OpenVoxDB that
# answers, as the server reaches it: with its own certificate. An array of
# { 'certname' => ..., 'value' => { 'name' => ..., 'release' => ... } }.
# Raises with the last error when none answers.
def os_facts(urls, tls)
  require 'net/http'
  require 'openssl'
  require 'uri'

  failure = nil
  urls.each do |url|
    uri  = URI("#{url.chomp('/')}/pdb/query/v4/facts/os")
    http = Net::HTTP.new(uri.host, uri.port)
    http.open_timeout = 10
    http.read_timeout = PDB_TIMEOUT
    if uri.scheme == 'https'
      http.use_ssl     = true
      http.verify_mode = OpenSSL::SSL::VERIFY_PEER
      http.ca_file     = tls[:ca]
      http.cert        = OpenSSL::X509::Certificate.new(File.read(tls[:cert]))
      http.key         = OpenSSL::PKey.read(File.read(tls[:key]))
    end
    response = http.request(Net::HTTP::Get.new(uri))
    raise "#{url} answered #{response.code}" unless response.is_a?(Net::HTTPSuccess)

    facts = JSON.parse(response.body)
    raise "#{url} did not answer with a list of facts" unless facts.is_a?(Array)

    return facts
  rescue StandardError => e
    failure = "#{url}: #{e.message.lines.first.to_s.strip}"
  end
  raise failure || 'no OpenVoxDB to ask'
end

# puppet.conf as [[section, setting, value, line number], ...].
def puppet_conf(path)
  lines = read_lines(path)
  return nil unless lines

  section = 'main'
  lines.each_with_index.each_with_object([]) do |(line, index), memo|
    if (name = line[/\A\s*\[\s*(\w+)\s*\]/, 1])
      section = name
    elsif (match = line.match(/\A\s*(\w+)\s*=\s*(.*?)\s*\z/))
      memo << [section, match[1], match[2], index + 1]
    end
  end
end

# A value of puppet.conf as Puppet takes it: without the quotes around it.
def unquote(value)
  value.to_s.gsub(/^["']|["']$/, '').strip
end

# Whether routes.yaml gives the server a puppetdb terminus or cache.
def puppetdb_route?(path)
  require 'yaml'
  routes = YAML.safe_load(File.read(path))
  return false unless routes.is_a?(Hash)

  named = lambda do |node|
    case node
    when Hash then node.values.any? { |value| named.call(value) }
    when Array then node.any? { |value| named.call(value) }
    else node.to_s == 'puppetdb'
    end
  end
  named.call(routes.values_at('server', 'master'))
rescue StandardError
  false
end

# Where the server stores reports. `puppet config print reportdir` cannot
# be asked: it answers with the agent's directory, since the server's
# vardir is server-var-dir in puppetserver.conf and not a Puppet setting.
# So it is reportdir where puppet.conf sets it, or reports under that
# vardir.
def server_reportdir(conf)
  vardir = Dir.glob(SERVER_CONFS).sort.flat_map { |file| read_lines(file) || [] }
              .reject { |line| line.match?(%r{\A\s*(?:#|//)}) }
              .filter_map { |line| line[/\b(?:server|master)-var-dir\s*[:=]\s*"?([^"\s,}#]+)/, 1] }.last || SERVER_VAR
  set = %w[server master main].filter_map { |section| (conf || []).reverse.find { |in_section, key, _, _| in_section == section && key == 'reportdir' } }.first
  set ? unquote(set[2]).gsub('$vardir', vardir) : File.join(vardir, 'reports')
end

def plural(count, noun)
  "#{count} #{noun}#{'s' unless count == 1}"
end

# Whether a metadata.json version requirement such as ">= 7.0.0 < 9.0.0",
# "8.x" or ">= 8.19.0 < 10.0.0" admits any release of a major: whether the
# range it describes and the range of the major overlap. A requirement that
# cannot be read is taken to admit it.
def admits_major?(requirement, major)
  return true if requirement.to_s.strip.empty?

  version = ->(segments) { Gem::Version.new(segments.join('.')) }
  next_after = ->(segments) { version.call(segments[0...-1] + [segments.last.to_i + 1]) }
  requirement.to_s.split('||').any? do |part|
    part = part.sub(/\A\s*(\S+)\s+-\s+(\S+)\s*\z/, '>= \1 <= \2').gsub(/(\d)[-+][0-9A-Za-z.-]+/, '\1')
    tokens = part.scan(/(>=|<=|~>|>|<|=)?\s*v?([0-9xX*]+(?:\.[0-9xX*]+){0,2})/)
    next true if tokens.empty?

    # The major is [low, high), and each comparator can only narrow it.
    low  = [version.call([major, 0, 0]), true]
    high = [version.call([major + 1, 0, 0]), false]
    from  = ->(bound, inclusive) { low = [bound, inclusive] if bound > low[0] || (bound == low[0] && !inclusive) }
    up_to = ->(bound, inclusive) { high = [bound, inclusive] if bound < high[0] || (bound == high[0] && !inclusive) }

    tokens.each do |operator, text|
      fixed = text.split('.').take_while { |segment| segment.match?(/\A\d+\z/) }
      next if fixed.empty?

      # "8.x", "8.5.x" and a bare "8" or "8.5" stand for every release
      # that starts that way.
      partial = fixed.length < text.split('.').length || (operator.nil? && fixed.length < 3)
      exact = version.call(fixed)
      case operator
      when '>=' then from.call(exact, true)
      when '>'  then partial ? from.call(next_after.call(fixed), true) : from.call(exact, false)
      when '<'  then up_to.call(exact, false)
      when '<=' then partial ? up_to.call(next_after.call(fixed), false) : up_to.call(exact, true)
      when '~>'
        from.call(exact, true)
        up_to.call(next_after.call(fixed.length > 1 ? fixed[0...-1] : fixed), false)
      else
        from.call(exact, true)
        partial ? up_to.call(next_after.call(fixed), false) : up_to.call(exact, true)
      end
    end
    low[0] < high[0] || (low[0] == high[0] && low[1] && high[1])
  end
rescue ArgumentError
  true
end

# "(production)", "(production, staging and 4 more)": where a finding is.
def places(labels)
  labels = labels.uniq
  shown = labels.first(3).join(', ')
  labels.size > 3 ? "(#{shown} and #{labels.size - 3} more)" : "(#{shown})"
end

# A value from environment.conf with the three settings Puppet fills in
# there. Anything else that starts with a dollar sign stays as it is.
def interpolate(value, known)
  value.gsub(/\$\{?(basemodulepath|environment|codedir)\b\}?/) { known[Regexp.last_match(1)] }
end

# The directories that hold modules, in groups: one for each environment,
# named after it, with the directories of its modulepath that are its own
# and its main manifest, and one for each directory of the basemodulepath,
# named by its path. `paths` is what puppet says of codedir,
# environmentpath, basemodulepath, default_manifest and
# disable_per_environment_manifest.
def module_groups(paths)
  base = paths['basemodulepath'].split(':').reject(&:empty?)
  groups = paths['environmentpath'].split(':').reject(&:empty?).flat_map do |dir|
    Dir.glob(File.join(dir, '*')).select { |env| File.directory?(env) }.sort.map do |env|
      conf = (read_lines(File.join(env, 'environment.conf')) || []).each_with_object({}) do |line, memo|
        match = line.match(/\A\s*(modulepath|manifest)\s*=\s*(.+?)\s*\z/)
        memo[match[1]] = match[2] if match
      end
      known = paths.merge('environment' => File.basename(env))
      own = interpolate(conf['modulepath'] || 'modules', known).split(':').reject(&:empty?).map { |entry| File.expand_path(entry, env) }.uniq - base
      manifest = paths['disable_per_environment_manifest'] == 'true' ? nil : conf['manifest']
      manifest = File.expand_path(interpolate(manifest || paths['default_manifest'], known), env)
      { label: File.basename(env), root: env, moduledirs: own, manifest: manifest, base: false }
    end
  end
  groups + base.map { |dir| { label: dir, root: File.dirname(dir), moduledirs: [dir], base: true } }
end

settings = ENV.fetch('PUPPET_SETTINGS', '').lines.each_with_object({}) do |line, memo|
  key, value = line.split('=', 2)
  memo[key.strip] = value.strip unless value.nil? || value.strip.empty?
end
conf_path = settings['config'] || '/etc/puppetlabs/puppet/puppet.conf'
# Where the code is, as puppet says or as packaged.
code_paths = {
  'codedir' => '/etc/puppetlabs/code',
  'environmentpath' => '/etc/puppetlabs/code/environments',
  'basemodulepath' => '/etc/puppetlabs/code/modules:/opt/puppetlabs/puppet/modules',
  'default_manifest' => './manifests',
  'disable_per_environment_manifest' => 'false',
}.to_h { |name, packaged| [name, settings[name] || packaged] }
environmentpath = code_paths['environmentpath']
basemodulepath  = code_paths['basemodulepath']

# 'host' is what each server and compiler has of its own, 'code' the
# environments, which the compilers have a copy of, and 'fleet' what
# OpenVoxDB knows of the agents: the three make 'all'. 'agent' is for a node
# that is an agent only, and checks its own package.
scope    = ENV.fetch('SCOPE', 'all')
on_agent = scope == 'agent'
role     = on_agent ? 'an agent' : 'a server'

result = { 'status' => 'not_installed', 'package' => nil, 'installed_version' => nil, 'ovox_major' => nil, 'platform' => nil, 'checks' => [] }
finish = lambda do |extra = {}|
  puts JSON.generate(result.merge(extra))
  exit(extra.key?('_error') ? 1 : 0)
end

# puppetserver is looked for too, as ovadm::get_version does, and
# puppet-agent on an agent.
server_pkg = (on_agent ? %w[openvox-agent puppet-agent] : %w[openvox-server puppetserver]).find { |pkg| installed_version(pkg) }
finish.call unless server_pkg

server_version = installed_version(server_pkg)
server_major   = major(server_version)
platform_key, platform_name = platform
result.merge!('package' => server_pkg, 'installed_version' => server_version, 'platform' => platform_name)

target = ENV.fetch('OVOX_MAJOR', '').strip
target = target.empty? ? server_major + 1 : target.to_i
result['ovox_major'] = target

data = UPGRADES[target]
unless data
  finish.call('status' => 'failed', '_error' => {
    'kind' => 'ovadm/upgrade-check',
    'msg' => "ovadm has no checks for an upgrade to OpenVox #{target}. It has them for: #{UPGRADES.keys.join(', ')}.",
  })
end

from  = data[:from]
guide = data[:guide]
checks = []
add = lambda do |name, status, detail, anchor: nil, items: []|
  checks << { 'check' => name, 'status' => status, 'detail' => detail, 'items' => items,
              'guide' => anchor ? "#{guide}##{anchor}" : guide }
end

# The rest is written for a server on the major before the target. The
# one check that says so belongs to the host.
own = %w[all host agent].include?(scope)
if server_major >= target
  add.call('installed_version', 'pass', "#{server_pkg} #{server_version} is already on #{target} or newer. Nothing to check.") if own
  finish.call('status' => 'pass', 'checks' => checks)
elsif server_major != from
  if own
    add.call('installed_version', 'fail',
             "#{server_pkg} #{server_version} is installed, and these checks are for #{role} on #{from}. Upgrade to the latest #{from}.x first.",
             anchor: 'before-you-upgrade')
  end
  finish.call('status' => 'fail', 'checks' => checks)
end

conf = puppet_conf(conf_path)

# An order for what is listed, with line 43 of a file before its line 111
# and Debian 9 before Debian 11.
natural = ->(text) { text.split(/(\d+)/).map { |part| part.match?(/\A\d+\z/) ? [0, part.to_i, ''] : [1, 0, part] } }

# Settings the target no longer has: on a server, a compiler and an agent.
removed_settings = lambda do
  if conf.nil?
    add.call('removed_settings', 'skip', "Could not read #{conf_path}.", anchor: 'removed-settings')
  else
    found = conf.select { |_, setting, _, _| data[:removed_settings].include?(setting) }
                .map { |section, setting, _, line| "#{setting} in [#{section}], line #{line}" }
    if found.any?
      add.call('removed_settings', 'warn',
               "#{conf_path} sets #{plural(found.size, 'setting')} that OpenVox #{target} removes, and then ignores without a message.",
               anchor: 'removed-settings', items: found)
    else
      add.call('removed_settings', 'pass', "#{conf_path} sets nothing that OpenVox #{target} removes.", anchor: 'removed-settings')
    end
  end
end

# Gems that did not come with a package.
added_gems = lambda do |pattern, pkg|
  files = pkg && package_files(pkg)
  next nil unless files

  Dir.glob(pattern).reject { |spec| files.include?(spec) }.map { |spec| File.basename(spec, '.gemspec') }.sort
end

# Gems added to the agent's Ruby: on every node, since each has an agent.
agent_gems = lambda do
  agent_pkg = %w[openvox-agent puppet-agent].find { |pkg| installed_version(pkg) }
  gems = added_gems.call(AGENT_GEMS, agent_pkg)
  anchor = 'reinstall-gems-added-to-the-agents-ruby'
  if gems.nil?
    add.call('agent_gems', 'skip', "Could not list the files of the agent package, so cannot tell which gems were added to the agent's Ruby.", anchor: anchor)
  elsif gems.any?
    add.call('agent_gems', 'warn',
             "#{plural(gems.size, 'gem')} added to the agent's Ruby. The Ruby in OpenVox #{target} looks in another directory, so each has to be reinstalled after the upgrade. A gem that the puppet_gem provider manages comes back with the first agent run.",
             anchor: anchor, items: gems)
  else
    add.call('agent_gems', 'pass', "No gems added to the agent's Ruby.", anchor: anchor)
  end
end

if %w[all host].include?(scope)
  # 1. Packages for this platform.
  if data[:no_server_platforms].include?(platform_key)
    add.call('server_packages', 'fail',
             "No OpenVox Server #{target} packages are built for #{platform_name}. Move the server to a supported platform before the upgrade.",
             anchor: 'before-you-upgrade')
  elsif data[:server_platforms].include?(platform_key)
    add.call('server_packages', 'pass', "OpenVox Server #{target} packages are built for #{platform_name}.", anchor: 'before-you-upgrade')
  else
    add.call('server_packages', 'warn',
             "ovadm does not know whether OpenVox Server #{target} packages are built for #{platform_name}. Check the supported platforms page.",
             anchor: 'before-you-upgrade')
  end

  # 2. On the latest release of the current major.
  installed = PACKAGES.each_with_object({}) do |pkg, memo|
    version = pkg == server_pkg ? server_version : installed_version(pkg)
    memo[pkg] = version if version
  end
  installed[server_pkg] ||= server_version
  offered = candidates(installed.keys)
  if offered.nil?
    add.call('latest_release', 'skip', "Could not ask the package manager what the repositories offer, so cannot tell whether this is the latest #{from}.x release.",
             anchor: 'before-you-upgrade')
  else
    behind = []
    other_major = []
    unknown = []
    installed.each do |pkg, version|
      candidate = offered[pkg]
      unknown << pkg if candidate == false
      next unless candidate && newer?(candidate, version)

      if major(candidate) == major(version)
        behind << "#{pkg} #{version} is installed, #{candidate} is available"
      else
        other_major << "#{pkg} #{version} is installed, the repository offers #{candidate}"
      end
    end
    source = DEB ? ' (apt data as of the last apt-get update)' : ''
    if behind.any?
      add.call('latest_release', 'warn',
               "Not on the latest #{from}.x release#{source}. Upgrade to it first: what #{target} removes may only log a deprecation warning there.",
               anchor: 'before-you-upgrade', items: behind)
    elsif other_major.any?
      add.call('latest_release', 'skip', "The configured repository is for another major version, so cannot tell whether this is the latest #{from}.x release.",
               anchor: 'before-you-upgrade', items: other_major)
    elsif unknown.any?
      add.call('latest_release', 'skip',
               "The package manager did not say what the repositories offer for #{unknown.join(', ')}, so cannot tell whether this is the latest #{from}.x release.",
               anchor: 'before-you-upgrade')
    else
      add.call('latest_release', 'pass', "The repositories offer nothing newer than #{server_pkg} #{server_version}#{source}.", anchor: 'before-you-upgrade')
    end
  end

  # 3. Settings the target no longer has.
  removed_settings.call

  # 4. A modified auth.conf keeps the rules it has.
  # A file that differs is a line of flags and a path, and rpm exits non-zero
  # for it. A command that failed exits non-zero with no such line.
  verify, verify_code = DEB ? run('dpkg', '-V', server_pkg) : run('rpm', '-V', server_pkg)
  differing = verify.to_s.lines.map(&:split).select do |fields|
    fields.first.to_s.match?(/\A(missing|[.?SM5DLUGTP]{8,9})\z/) && fields.last.to_s.start_with?('/')
  end
  if verify.nil? || (!verify_code&.zero? && differing.empty?)
    add.call('auth_conf', 'skip', "Could not verify #{AUTH_CONF} against the #{server_pkg} package.", anchor: 'server-and-openvoxdb-changes')
  else
    line = differing.find { |fields| fields.last == AUTH_CONF }
    if line.nil? || (line.first != 'missing' && line.first[2] != '5')
      add.call('auth_conf', 'pass', "#{AUTH_CONF} is the packaged file, so the upgrade replaces it with the OpenVox Server #{target} rules.",
               anchor: 'server-and-openvoxdb-changes')
    elsif line.first == 'missing'
      add.call('auth_conf', 'warn', "#{AUTH_CONF} is missing.", anchor: 'server-and-openvoxdb-changes')
    else
      beside = DEB ? 'auth.conf.dpkg-dist' : 'auth.conf.rpmnew'
      add.call('auth_conf', 'warn',
               "#{AUTH_CONF} differs from the packaged file. The upgrade keeps it, with its OpenVox Server #{from} rules, and puts the new file beside it as #{beside}. Carry the rule changes over after the upgrade, or in the module that manages the file.",
               anchor: 'server-and-openvoxdb-changes')
    end
  end

  # 5. Report files, when the default for `reports` changes.
  if data[:reports_default]
    anchor = 'report-storage-is-now-opt-in'
    set = (conf || []).select { |section, setting, _, _| setting == 'reports' && %w[main server master].include?(section) }
    if conf.nil?
      add.call('report_storage', 'skip', "Could not read #{conf_path}.", anchor: anchor)
    elsif set.any?
      add.call('report_storage', 'pass', "reports = #{set.last[2]} is set in #{conf_path} and keeps its value.", anchor: anchor)
    else
      reportdir = server_reportdir(conf)
      cutoff = Time.now - (REPORT_DAYS * 86_400)
      recent = Dir.glob(File.join(reportdir, '*')).select { |dir| File.directory?(dir) && File.mtime(dir) > cutoff }
      if recent.any?
        add.call('report_storage', 'warn',
                 "reports is not set, and #{reportdir} has reports from #{plural(recent.size, 'node')} in the last #{REPORT_DAYS} days. The default changes to #{data[:reports_default]}, so OpenVox #{target} stops writing them. Set reports = store in #{conf_path} to keep them.",
                 anchor: anchor)
      else
        add.call('report_storage', 'pass', "reports is not set, and nothing was written to #{reportdir} in the last #{REPORT_DAYS} days.", anchor: anchor)
      end
    end
  end

  # 6. Deprecation warnings the server has logged.
  if File.readable?(SERVER_LOG)
    total = 0
    messages = Hash.new(0)
    File.foreach(SERVER_LOG, encoding: 'UTF-8') do |raw|
      line = raw.scrub
      next unless line.match?(/deprecat/i)

      total += 1
      # Without the timestamp, the level and the thread, the same warning
      # from two requests is one message.
      message = line.sub(/\A\S+\s+(?:[A-Z]+\s+)?(?:\[[^\]]*\]\s+)*/, '').strip[0, 300]
      messages[message] += 1 if messages.key?(message) || messages.size < 500
    end
    if total.positive?
      top = messages.sort_by { |message, count| [-count, message] }.first(MAX_MESSAGES).map { |message, count| "#{count}x #{message}" }
      shown = messages.size > MAX_MESSAGES ? ", the #{MAX_MESSAGES} most frequent below" : ''
      add.call('deprecation_warnings', 'warn',
               "Deprecation warnings in #{SERVER_LOG}: #{plural(total, 'line')}, #{plural(messages.size, 'distinct message')}#{shown}. Resolve them before the upgrade.",
               anchor: 'before-you-upgrade', items: top)
    else
      add.call('deprecation_warnings', 'pass', "#{SERVER_LOG} mentions no deprecation. It covers the time since the log was last rotated.", anchor: 'before-you-upgrade')
    end
  else
    add.call('deprecation_warnings', 'skip', "Could not read #{SERVER_LOG}.", anchor: 'before-you-upgrade')
  end

  # 7 and 8. Gems that did not come with the packages.
  agent_gems.call

  gems = added_gems.call(SERVER_GEMS, server_pkg)
  anchor = 'review-ruby-code-for-ruby-40'
  if gems.nil?
    add.call('server_gems', 'skip', "Could not list the files of #{server_pkg}, so cannot tell which gems were added with puppetserver gem.", anchor: anchor)
  elsif gems.any?
    add.call('server_gems', 'warn',
             "#{plural(gems.size, 'gem')} installed with puppetserver gem. These carry over the upgrade; check that each supports the Ruby level of OpenVox Server #{target}.",
             anchor: anchor, items: gems)
  else
    add.call('server_gems', 'pass', 'No gems installed with puppetserver gem.', anchor: anchor)
  end
end

if %w[all code].include?(scope)
  # What was found, by check, as the text of the finding and where it is.
  found = Hash.new { |hash, check| hash[check] = Hash.new { |texts, text| texts[text] = [] } }
  scanned = Hash.new(0)
  note = ->(check, text, group) { found[check][text] << group[:label] }
  relative = ->(path, group) { path.delete_prefix("#{group[:root]}/") }

  scan = lambda do |path, group, check, patterns|
    lines = read_lines(path)
    next unless lines

    scanned[check] += 1
    text = nil
    patterns.each do |pattern|
      next if pattern[:unless_file] && (text ||= lines.join).match?(pattern[:unless_file])

      lines.each_with_index do |line, index|
        match = line.match?(/\A\s*#/) ? nil : line.match(pattern[:match])
        next unless match

        what = pattern[:what]&.sub('%s', match[1].to_s)
        note.call(check, ["#{relative.call(path, group)}:#{index + 1}", what].compact.join(': '), group)
      end
    end
  end

  groups = module_groups(code_paths)
  deferred = [{ match: /\bDeferred\s*(?:\(|\.new\b)/ }]
  modules = 0
  groups.each do |group|
    # The main manifest is a file, or a directory read all the way down.
    unless group[:base]
      main = File.directory?(group[:manifest]) ? Dir.glob(File.join(group[:manifest], '**', '*.pp')).sort : [group[:manifest]]
      main.each { |path| scan.call(path, group, :deferred, deferred) }
    end

    group[:moduledirs].each do |moduledir|
      Dir.glob(File.join(moduledir, '*')).select { |dir| File.directory?(dir) }.sort.each do |dir|
        modules += 1
        metadata = begin
          JSON.parse(File.read(File.join(dir, 'metadata.json'), encoding: 'UTF-8').scrub)
        rescue SystemCallError, JSON::ParserError
          nil
        end
        if metadata.is_a?(Hash)
          requirements = Array(metadata['requirements']).select { |entry| entry.is_a?(Hash) }
          entry = %w[openvox puppet].filter_map { |name| requirements.find { |candidate| candidate['name'] == name } }.first
          if entry && !admits_major?(entry['version_requirement'], target)
            note.call(:metadata, "#{metadata['name'] || File.basename(dir)} #{metadata['version']}: #{entry['name']} #{entry['version_requirement']}".squeeze(' '), group)
          end
        end

        Dir.glob(File.join(dir, '{manifests,functions}', '**', '*.pp')).sort.each { |path| scan.call(path, group, :deferred, deferred) }
        Dir.glob(File.join(dir, 'lib', '**', '*.rb')).sort.each do |path|
          scan.call(path, group, :ruby_code, data[:ruby_code])
          scan.call(path, group, :fact_code, data[:fact_code])
        end
      end
    end
  end

  # Findings as items, the same finding in several environments once.
  listed = lambda do |check|
    items = found[check].sort_by { |text, _| natural.call(text) }.map { |text, labels| "#{text} #{places(labels)}" }
    more = items.size > MAX_ITEMS ? " The first #{MAX_ITEMS} are below." : ''
    [items.first(MAX_ITEMS), items.size, more]
  end
  where = "#{plural(groups.count { |group| !group[:base] }, 'environment')} under #{environmentpath}"

  if modules.zero?
    %w[module_metadata deferred_functions ruby_code fact_code].each do |name|
      add.call(name, 'skip', "Found no modules in #{where} or in #{basemodulepath}.", anchor: 'test-then-upgrade')
    end
  else
    items, total, more = listed.call(:metadata)
    if total.positive?
      add.call('module_metadata', 'warn',
               "The metadata.json of #{plural(total, 'module')} in #{where} does not admit OpenVox #{target}. Nothing enforces that when a catalog is compiled; it says the release was not tested on #{target}. Look for a newer release of each.#{more}",
               anchor: 'test-then-upgrade', items: items)
    else
      add.call('module_metadata', 'pass', "No module's metadata.json in #{where} excludes OpenVox #{target}.", anchor: 'test-then-upgrade')
    end

    anchor = 'deferred-functions-are-preprocessed-again-by-default'
    items, total, more = listed.call(:deferred)
    if total.positive?
      add.call('deferred_functions', 'warn',
               "Deferred is used in #{plural(total, 'place')}. OpenVox #{target} agents resolve deferred functions before the run starts, so one that needs something the same run installs fails. Check each, or set preprocess_deferred = false on the agents.#{more}",
               anchor: anchor, items: items)
    else
      add.call('deferred_functions', 'pass', "No Deferred in #{plural(scanned[:deferred], 'manifest')}.", anchor: anchor)
    end

    # Nothing found is not a pass: a pattern finds what it was written for.
    { ruby_code: ['review-ruby-code-for-ruby-40', 'the Ruby in'], fact_code: ['review-custom-facts-for-openfact-6', 'the OpenFact in'] }.each do |check, (link, what)|
      items, total, more = listed.call(check)
      if total.positive?
        add.call(check.to_s, 'warn',
                 "#{plural(total, 'line')} in the modules' Ruby code that #{what} OpenVox #{target} treats differently. The scan knows a few patterns only; run the modules' unit tests as well.#{more}",
                 anchor: link, items: items)
      else
        add.call(check.to_s, 'info',
                 "None of the known patterns in #{plural(scanned[check], 'Ruby file')}. That is not a test: the scan knows a few patterns for what #{what} OpenVox #{target} treats differently. Run the modules' unit tests.",
                 anchor: link)
      end
    end
  end
end

# The agents OpenVoxDB knows of, by platform. Optional: a server that sends
# nothing to OpenVoxDB has no list of its agents, and that is not a finding.
# A server sends to OpenVoxDB when it has a puppetdb.conf, or when
# puppet.conf or routes.yaml names the puppetdb terminus; with no
# server_urls, the terminus goes to its default.
if %w[all fleet].include?(scope)
  anchor = 'before-you-upgrade'
  confdir  = settings['confdir'] || File.dirname(conf_path)
  pdb_conf = File.join(confdir, 'puppetdb.conf')
  routes   = settings['route_file'] || File.join(confdir, 'routes.yaml')
  pdb_settings = puppet_conf(pdb_conf)
  urls = (pdb_settings || []).select { |section, setting, _, _| section == 'main' && setting == 'server_urls' }
                             .flat_map { |_, _, value, _| value.split(',') }.map(&:strip).reject(&:empty?)
  of_server = lambda do |name|
    found = %w[server master main].filter_map { |section| (conf || []).reverse.find { |in_section, key, _, _| in_section == section && key == name } }.first
    found ? unquote(found[2]) : ''
  end
  in_use = !pdb_settings.nil? ||
           of_server.call('reports').split(',').map(&:strip).include?('puppetdb') ||
           (of_server.call('storeconfigs').casecmp?('true') && of_server.call('storeconfigs_backend') == 'puppetdb') ||
           puppetdb_route?(routes)
  by_default = urls.empty? ? " #{PDB_DEFAULT_URL} is where the server sends by default: #{pdb_conf} names no server_urls." : ''
  urls = [PDB_DEFAULT_URL] if urls.empty?
  if !in_use
    add.call('agent_platforms', 'info',
             "The server sends nothing to OpenVoxDB (no #{pdb_conf}, and no puppetdb terminus in #{conf_path} or #{routes}), so there is no list of agents to check the platforms of.",
             anchor: anchor)
  else
    certname = settings['certname'] || Socket.gethostname.downcase
    ssldir   = File.join(confdir, 'ssl')
    tls = {
      ca: settings['localcacert'] || File.join(ssldir, 'certs', 'ca.pem'),
      cert: settings['hostcert'] || File.join(ssldir, 'certs', "#{certname}.pem"),
      key: settings['hostprivkey'] || File.join(ssldir, 'private_keys', "#{certname}.pem"),
    }
    facts = begin
      os_facts(urls, tls)
    rescue StandardError => e
      add.call('agent_platforms', 'skip', "Could not ask OpenVoxDB for the agents' platforms. #{e.message}.#{by_default}", anchor: anchor)
      nil
    end

    if facts
      nodes = facts.select { |fact| fact.is_a?(Hash) && fact['value'].is_a?(Hash) }
      dropped = Hash.new { |hash, name| hash[name] = [] }
      nodes.each do |fact|
        key, name = fact_platform(fact['value'])
        dropped[name] << fact['certname'].to_s if data[:no_agent_platforms].include?(key)
      end
      if nodes.empty?
        add.call('agent_platforms', 'skip', "OpenVoxDB at #{urls.join(', ')} has the os fact of no node.", anchor: anchor)
      elsif dropped.any?
        items = dropped.sort_by { |name, _| natural.call(name) }.map { |name, names| "#{name}: #{plural(names.size, 'agent')} #{places(names.sort)}" }
        add.call('agent_platforms', 'warn',
                 "#{plural(dropped.values.sum(&:size), 'agent')} of the #{nodes.size} in OpenVoxDB #{dropped.values.sum(&:size) == 1 ? 'is' : 'are'} on a platform with no OpenVox #{target} packages. Each needs a new platform before its agent can be upgraded.",
                 anchor: anchor, items: items)
      else
        add.call('agent_platforms', 'pass', "None of the #{plural(nodes.size, 'agent')} in OpenVoxDB is on a platform that OpenVox #{target} has no packages for.", anchor: anchor)
      end
    end
  end
end

# A node that is an agent only: its platform, how it finds its server, and
# what the servers are checked for that an agent has too.
if on_agent
  if data[:no_agent_platforms].include?(platform_key)
    add.call('agent_packages', 'fail',
             "No OpenVox #{target} agent packages are built for #{platform_name}. Move the node to a supported platform before upgrading its agent.",
             anchor: 'before-you-upgrade')
  elsif data[:agent_platforms].include?(platform_key)
    add.call('agent_packages', 'pass', "OpenVox #{target} agent packages are built for #{platform_name}.", anchor: 'before-you-upgrade')
  else
    add.call('agent_packages', 'warn',
             "ovadm does not know whether OpenVox #{target} agent packages are built for #{platform_name}. Check the supported platforms page.",
             anchor: 'before-you-upgrade')
  end

  # What tells the agent which server to contact. [agent] wins over [main].
  if data[:server_default_removed]
    anchor = 'agents-no-longer-default-to-a-server-named-puppet'
    # As Puppet reads them: `server = ""` names no server, and
    # `use_srv_records = "true"` is true.
    setting = lambda do |name|
      found = %w[agent main].filter_map { |section| (conf || []).reverse.find { |in_section, key, value, _| in_section == section && key == name && !unquote(value).empty? } }.first
      found && [found[0], found[1], unquote(found[2]), found[3]]
    end
    named = setting.call('server') || setting.call('server_list')
    srv   = setting.call('use_srv_records')
    if conf.nil?
      add.call('server_setting', 'skip', "Could not read #{conf_path}.", anchor: anchor)
    elsif named
      add.call('server_setting', 'pass', "#{named[1]} = #{named[2]} is set in [#{named[0]}] of #{conf_path}.", anchor: anchor)
    elsif srv && srv[2].casecmp?('true')
      add.call('server_setting', 'pass', "use_srv_records is set in [#{srv[0]}] of #{conf_path}, so the agent finds its server through DNS SRV records.", anchor: anchor)
    else
      add.call('server_setting', 'fail',
               "#{conf_path} sets neither server nor server_list, and SRV records are not in use, so this agent contacts the OpenVox #{from} default, a host named puppet. OpenVox #{target} has no default, and the agent fails. Set it before the upgrade: puppet config set server <NAME> --section main",
               anchor: anchor)
    end
  end

  removed_settings.call
  agent_gems.call
end

statuses = checks.map { |check| check['status'] }
overall =
  if statuses.include?('fail') then 'fail'
  elsif statuses.include?('warn') || statuses.include?('skip') then 'warn'
  else 'pass'
  end
finish.call('status' => overall, 'checks' => checks)
RUBY

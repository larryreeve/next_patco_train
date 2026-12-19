# frozen_string_literal: true
require 'base64'
require 'json'
require 'net/http'
require 'openssl'
require 'tmpdir'

class Connect
  class Pending < StandardError; end
  class Conflict < StandardError; end

  def initialize
    @kid = ENV.fetch('ASC_KEY_ID')
    @issuer = ENV.fetch('ASC_ISSUER_ID')
    @key = OpenSSL::PKey.read(File.read(ENV.fetch('ASC_KEY_PATH')))
  end

  def encode(bytes)
    Base64.urlsafe_encode64(bytes, padding: false)
  end

  def token
    now = Time.now.to_i
    body = {iss: @issuer, aud: 'appstoreconnect-v1', iat: now, exp: now + 600}
    message = [encode(JSON.generate(alg: 'ES256', kid: @kid, typ: 'JWT')),
               encode(JSON.generate(body))].join('.')
    # JWT uses fixed-width r and s, not OpenSSL's DER encoding.
    der = @key.sign(OpenSSL::Digest::SHA256.new, message)
    raw = OpenSSL::ASN1.decode(der).value.map { |n| n.value.to_s(2).rjust(32, "\0") }.join
    message + '.' + encode(raw)
  end

  def request(path, filters = {}, payload = nil)
    uri = URI("https://api.appstoreconnect.apple.com/v1/#{path}")
    uri.query = URI.encode_www_form(filters.transform_keys { |k| "filter[#{k}]" }) unless filters.empty?
    req = payload ? Net::HTTP::Post.new(uri) : Net::HTTP::Get.new(uri)
    req['Authorization'] = "Bearer #{token}"
    if payload
      req['Content-Type'] = 'application/json'
      req.body = JSON.generate(payload)
    end
    response = Net::HTTP.start(uri.host, 443, use_ssl: true, open_timeout: 10, read_timeout: 30) { |http| http.request(req) }
    code = response.code.to_i
    raise Pending, "HTTP #{code}" if code == 429 || code >= 500
    raise Conflict, response.body if code == 409 && payload
    raise "App Store Connect #{code}: #{response.body}" unless response.is_a?(Net::HTTPSuccess)
    return if payload

    result = JSON.parse(response.body)
    raise 'Ambiguous results; refusing to deploy' if result.dig('links', 'next')
    result.fetch('data')
  rescue Timeout::Error, EOFError, SocketError, Errno::ECONNRESET, Errno::ETIMEDOUT => e
    raise Pending, e.message
  end
end

class Deployment
  APP = '6807586066'
  GROUP = 'NextPatcoTrain Internal Testers'

  def initialize(api, version, number)
    @api = api
    @filters = {app: APP, version: number, 'preReleaseVersion.version' => version,
                'preReleaseVersion.platform' => 'IOS'}
  end

  def group
    rows = @api.request('betaGroups', app: APP, name: GROUP, isInternalGroup: 'true')
    row = rows.first
    unless rows.size == 1 && row.dig('attributes', 'name') == GROUP &&
           row.dig('attributes', 'isInternalGroup') == true
      raise "Expected one internal group named #{GROUP}; no changes made"
    end
    row.fetch('id')
  end

  def build
    rows = @api.request('builds', @filters)
    raise 'Multiple matching builds' if rows.size > 1
    rows.first
  end

  def preflight
    @group = group
    raise 'Build already exists; use --resume' if build
  end

  def check(now)
    row = build
    return 'Waiting for build to appear' unless row
    id = row.fetch('id')
    attrs = row.fetch('attributes')
    raise 'Build expired' if attrs['expired']
    case attrs.fetch('processingState')
    when 'PROCESSING' then return 'Apple is processing the build'
    when 'VALID' then @processed ||= now
    else raise "Processing failed: #{attrs['processingState']}"
    end

    state = @api.request("builds/#{id}/buildBetaDetail").fetch('attributes').fetch('internalBuildState')
    case state
    when 'PROCESSING', 'IN_EXPORT_COMPLIANCE_REVIEW' then return state
    when 'READY_FOR_BETA_TESTING', 'IN_BETA_TESTING' then nil
    else raise "Internal testing blocked: #{state}. Resolve in App Store Connect and resume."
    end

    current = group
    @group ||= current
    raise 'Internal group changed during deployment' unless current == @group
    members = @api.request('builds', @filters.merge(betaGroups: current, id: id))
    if members.any? { |b| b.fetch('id') == id }
      return :available if state == 'IN_BETA_TESTING'
      return "Assigned; waiting for internal testing (#{state})"
    end
    return 'Waiting for automatic group assignment' if now - @processed < 90
    return 'Waiting for confirmed group membership' if @assigned

    puts "Assigning build to #{GROUP}"
    begin
      @api.request("betaGroups/#{current}/relationships/builds", {}, data: [{type: 'builds', id: id}])
    rescue Connect::Conflict => e
      # Automatic assignment may have occurred between the read and the write.
      @conflict = e.message
    end
    @assigned = true
    'Rechecking group membership and testing status'
  end

  def wait
    clock = -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }
    deadline = clock.call + 2700
    while clock.call < deadline
      begin
        status = check(clock.call)
        return puts("Confirmed: #{GROUP} has access and internal testing is active.") if status == :available
        puts status
      rescue Connect::Pending => e
        warn "Temporary API issue: #{e.message}"
      end
      sleep 30
    end
    raise "Internal availability not confirmed within 45 minutes. #{@conflict} Use --resume."
  end
end

def upload(version, number)
  Dir.mktmpdir('PATCO-release') do |dir|
    archive = File.join(Dir.mktmpdir("PATCO#{number}-"), 'NextPATCOTrain.xcarchive')
    puts "Retaining local archive at #{archive}"
    options = File.join(dir, 'ExportOptions.plist')
    File.write(options, <<~XML)
      <plist version="1.0"><dict>
      <key>destination</key><string>upload</string>
      <key>method</key><string>app-store-connect</string>
      <key>manageAppVersionAndBuildNumber</key><false/>
      <key>signingStyle</key><string>automatic</string>
      <key>teamID</key><string>7FQL759JRD</string>
      </dict></plist>
    XML
    system('xcodebuild', '-quiet', '-project', 'NextPATCOTrain.xcodeproj', '-scheme', 'NextPATCOTrain',
           '-configuration', 'Release', '-destination', 'generic/platform=iOS', '-archivePath', archive,
           '-allowProvisioningUpdates', "CURRENT_PROJECT_VERSION=#{number}", 'archive') or raise 'Archive failed'
    info = File.join(archive, 'Info.plist')
    {'CFBundleIdentifier'=>'com.rhome.patconext', 'CFBundleVersion'=>number, 'CFBundleShortVersionString'=>version}.each do |key, expected|
      actual = IO.popen(['plutil', '-extract', "ApplicationProperties.#{key}", 'raw', info], &:read).strip
      raise "Unexpected archive #{key}: #{actual}" unless actual == expected
    end
    system('xcodebuild', '-exportArchive', '-archivePath', archive, '-exportOptionsPlist', options,
           '-exportPath', File.join(dir, 'export'), '-allowProvisioningUpdates') or raise 'Upload failed'
    puts 'Upload succeeded. Internal availability not yet confirmed.'
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    $stdout.sync = true
    Dir.chdir(File.expand_path('..', __dir__))
    resume = ARGV.first == '--resume'
    ARGV.shift if resume
    version, number = ARGV
    unless ARGV.size == 2 && version =~ /\A\d+\.\d+\.\d+\z/ && number =~ /\A[1-9]\d*\z/
      abort 'Usage: ruby Tools/deploy.rb [--resume] VERSION BUILD'
    end
    puts "Next PATCO Train #{version} (#{number})"
    deployment = Deployment.new(Connect.new, version, number)
    unless resume
      deployment.preflight
      upload(version, number)
    end
    deployment.wait
  rescue StandardError => e
    abort e.message
  end
end

require "tmpdir"
require "fileutils"
require "plist"

# Exercise the real lane without credentials, Xcode, or Fastlane side effects.
module SharedValues
  MATCH_PROVISIONING_PROFILE_MAPPING = :profiles
end
module UI
  def self.user_error!(message) = raise(message)
  def self.success(_message); end
  def self.important(_message); end
end
# Files loaded with require see only FastlaneCore::UI; a bare UI is a NameError there.
module FastlaneCore
  UI = ::UI
end
module Spaceship
  module ConnectAPI
    module BundleId
      def self.find(identifier) = ($app_ids || []).include?(identifier) ? identifier : nil
      def self.create(name:, platform:, identifier:) = ($app_ids ||= []) << identifier
    end
    module Device
      StubDevice = Struct.new(:udid)
      def self.devices_for_platform(platform:, include_mac_in_profiles:)
        raise "Expected iOS device query" unless platform == "ios" && include_mac_in_profiles == false
        ($portal_udids || []).map { |udid| StubDevice.new(udid) }
      end
    end
  end
end

def default_platform(_platform); end
def import(_path); end # Production lanes have their own tests.
def platform(_name) = yield
def before_all; end
def desc(_text); end
def lane(name, &block)
  ($lanes ||= {})[name] = block
end
def app_store_connect_api_key(**_options) = :test_key

def lane_context = { profiles: $profiles }
def match(**options)
  ($matches ||= []) << options
  suffix = options[:force] ? "regenerated-456" : "initial-123"
  $profiles = options.fetch(:app_identifier).to_h { |id| [id, "match AdHoc #{id} #{suffix}"] }
  $profiles.each_key { |id| ENV["sigh_#{id}_adhoc_profile-path"] = "/test/#{id}-#{suffix}.mobileprovision" }
end

def sh(*args)
  $commands << args
  if args.first == "xcodebuild"
    raise "Unexpected source build" unless args[1] == "-exportArchive"
    options = Plist.parse_xml(args[args.index("-exportOptionsPlist") + 1])
    raise "Stale profile names" unless options.fetch("provisioningProfiles") == $profiles
    raise "Build number may change" unless options.fetch("manageAppVersionAndBuildNumber") == false
    destination = args[args.index("-exportPath") + 1]
    FileUtils.mkdir_p(destination)
    File.write(File.join(destination, "export.ipa"), "test signed IPA")
  elsif args.include?("--prepare-profiles")
    raise "Expected devices missing during prepare" unless args.include?("--expected-devices")
    devices = Plist.parse_xml(args[args.index("--expected-devices") + 1])
    raise "Wrong expected devices" unless devices == $portal_udids.sort
  elsif args.include?("--ipa")
    raise "Expected devices missing during IPA check" unless args.include?("--expected-devices")
    raise "invalid signed entitlements" if $reject_ipa
  end
end

load File.expand_path("../Fastfile", __dir__)
%w[APP_STORE_CONNECT_API_KEY_ID APP_STORE_CONNECT_API_ISSUER_ID APP_STORE_CONNECT_API_KEY_CONTENT].each do |key|
  ENV[key] = "test-only"
end
# The check shells out to the verifier; the test decides its answer.
def ad_hoc_profiles_need_regeneration?(_verifier, _archive, _app, profile_manifest, expected_devices_path)
  $checked << [Plist.parse_xml(profile_manifest), Plist.parse_xml(expected_devices_path)]
  $needs_regeneration
end
Object.send(:remove_const, :IOS_ROOT)
Dir.mktmpdir("firebase-lane-test-") do |directory|
  Object.const_set(:IOS_ROOT, directory)
  %w[PitchPerfect TagMaster].each do |app|
    $portal_udids = %w[NEW-IPHONE OLD-PHONE]
    $commands = []
    $matches = []
    $checked = []
    $needs_regeneration = false
    $reject_ipa = false
    $lanes.fetch(:export_firebase_private).call(app: app, archive: directory)
    raise "Profiles regenerated needlessly for #{app}" unless $matches.length == 1
    raise "Profiles weren't checked for #{app}" unless $checked.length == 1
    raise "IPA not copied" unless File.exist?(File.join(directory, "build", "#{app}-private.ipa"))
    expected_count = app == "PitchPerfect" ? 3 : 1
    raise "Watch App ID not registered once" unless $app_ids == ["depollsoft.pitchperfect.private.watchkitapp"]
    raise "Incorrect profile coverage" unless $profiles.length == expected_count
    raise "Archive wasn't checked first" unless $commands.first.include?("--archive")
    raise "IPA wasn't verified" unless $commands.last.include?("--ipa")
    FileUtils.rm_rf(File.join(directory, "build"))

    # A stale portal profile missing a newly registered iPhone triggers forced regeneration for both apps.
    $commands = []
    $matches = []
    $checked = []
    $needs_regeneration = true
    $lanes.fetch(:export_firebase_private).call(app: app, archive: directory)
    raise "Stale profiles weren't regenerated for #{app}" unless $matches.length == 2 && $matches.last[:force]
    raise "Regenerated profile name wasn't exported" unless $profiles.values.all? { |name| name.end_with?("regenerated-456") }
    FileUtils.rm_rf(File.join(directory, "build"))
    $needs_regeneration = false

    # Invalid IPA is rejected and never copied to build/.
    $reject_ipa = true
    begin
      $lanes.fetch(:export_firebase_private).call(app: app, archive: directory)
      raise "Invalid IPA was accepted"
    rescue RuntimeError => error
      raise unless error.message == "invalid signed entitlements"
    end
    raise "Invalid IPA was published" if File.exist?(File.join(directory, "build", "#{app}-private.ipa"))
    $reject_ipa = false

    # Empty portal device list fails fast before exporting.
    $portal_udids = []
    begin
      $lanes.fetch(:export_firebase_private).call(app: app, archive: directory)
      raise "Empty portal device list was accepted"
    rescue RuntimeError => error
      raise unless error.message.include?("No enabled iOS devices")
    end
  end
end
puts "PASS: both apps verify portal devices, regenerate stale profiles, and reject invalid IPAs"

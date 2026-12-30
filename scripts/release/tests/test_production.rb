# Run the actual Fastlane lanes with store/build operations replaced by recorders.
require 'tmpdir'
require 'fileutils'
require 'json'

module UI
  def self.user_error!(message) = raise(message)
  def self.success(_message); end
  def self.important(_message); end
end
# Files loaded with require see only FastlaneCore::UI; a bare UI is a NameError there.
module FastlaneCore
  UI = ::UI
  module BuildWatcher
    def self.wait_for_build_processing_to_be_complete(**options)
      $calls << [:watch, options]
      $processed_build
    end
  end
end
module SharedValues
  MATCH_PROVISIONING_PROFILE_MAPPING = :profiles
end
module Spaceship
  module ConnectAPI
    module BundleId
      def self.find(identifier) = $app_ids.include?(identifier) ? identifier : nil
      def self.create(name:, platform:, identifier:) = $app_ids << identifier
    end
    class App
      def id = 'store-app'
      def self.find(identifier)
        $seen_identifier = identifier
        new
      end
      def get_builds(**_options) = $existing_build ? [Struct.new(:app_version).new('2.0.9')] : []
      def get_app_store_versions(**options)
        $version_query = options
        [$store_version].compact
      end
    end
  end
end

def platform(name)
  $platform = name
  yield
end
def desc(_text); end
def sleep(_seconds)
  $store_version.app_version_state = $next_state
end
def lane(name, &block) = ($lanes ||= {})[[$platform, name]] = block

def sh(*args)
  $calls << [:validate, args]
  raise 'Rejected capture' if $reject_capture && args.include?('--validate-only')
end
def app_store_connect_api_key(**_options) = :test_key
def lane_context = {profiles: $profiles}
def match(**options)
  $calls << [:match, options]
  $profiles = options[:app_identifier].to_h { |id| [id, "match AppStore #{id}"] }
end
def update_code_signing_settings(**options) = $calls << [:sign, options]
def build_app(**options)
  $calls << [:build_ios, options]
  '/test/app.ipa'
end
def upload_to_app_store(**options)
  raise 'Fastlane forbids build_number with ipa' if options[:build_number] && options[:ipa]
  $calls << [:upload_ios, options]
end
def gradle(**options) = $calls << [:build_android, options]
def upload_to_play_store(**options)
  $calls << [:upload_android, options]
  raise 'Watch submission failed' if options[:track] == $fail_play_track
  if $commit_without_review
    code = options[:track] == 'wear:production' ? 1800000001 : 1800000000
    release = play_release('NOT_SENT_FOR_REVIEW', code, options[:track])
    options[:track] == 'wear:production' ? ($wear_releases = [release]) : ($play_releases = [release])
  end
end
def assert(value, message)
  raise(message) unless value
end

load File.expand_path('../production.rb', __dir__)

def play_release(state, code = 1800000000, track = 'production')
  artifact = Struct.new(:version_code).new(code)
  Struct.new(:track, :active_artifacts, :release_lifecycle_state)
    .new(track, [artifact], "RELEASE_LIFECYCLE_STATE_#{state}")
end

def production_play_releases(package, key, track = 'production')
  $play_query = [package, key, track]
  if track == 'wear:production'
    $wear_releases || ($existing_build ? [play_release('PUBLISHED', 1800000001, track)] : [])
  else
    $play_releases || ($existing_build ? [play_release('PUBLISHED')] : [])
  end
end

def production_play_tracks(_package, _key) = $play_tracks || ['production', 'wear:production']

source_root = RELEASE_ROOT
Object.send(:remove_const, :RELEASE_ROOT)
Dir.mktmpdir('production-lane-test-') do |directory|
  Object.const_set(:RELEASE_ROOT, directory)
  FileUtils.mkdir_p(File.join(directory, 'scripts/release'))
  FileUtils.cp(File.join(source_root, 'scripts/release/apps.json'), File.join(directory, 'scripts/release/apps.json'))
  %w[APP_STORE_CONNECT_API_KEY_ID APP_STORE_CONNECT_API_ISSUER_ID APP_STORE_CONNECT_API_KEY_CONTENT
     PLAY_SERVICE_ACCOUNT_JSON_PATH ANDROID_UPLOAD_KEYSTORE_PATH ANDROID_UPLOAD_KEYSTORE_PASSWORD
     ANDROID_UPLOAD_KEY_ALIAS ANDROID_UPLOAD_KEY_PASSWORD].each { |key| ENV[key] = 'test-only' }
  ENV['RELEASE_ASSETS'] = File.join(directory, 'assets')
  %w[tagmaster pitchperfect].each do |app|
    FileUtils.mkdir_p(File.join(directory, 'releases', app))
    File.write(File.join(directory, 'releases', app, 'release.json'), JSON.generate({
      platforms: {ios: {version: '2.0.9', build: 1800000000}, android: {version: '5.2.9', build: 1800000000}}
    }))
    project = File.join(directory, 'iOS', app, "#{app}.xcodeproj")
    FileUtils.mkdir_p(project)
    File.write(File.join(project, 'project.pbxproj'), 'original project')
    [[app, "#{app}.entitlements"], ['PitchPerfectWidget', 'PitchPerfectWidget.entitlements']].each do |target, filename|
      path = File.join(directory, 'iOS', app, target)
      FileUtils.mkdir_p(path)
      File.write(File.join(path, filename), '<string>development</string>')
    end
    $calls = []
    $app_ids = []
    2.times { $lanes.fetch([:ios, :provision_production]).call(app: app) }
    assert($app_ids == (app == 'pitchperfect' ? %w[depollsoft.pitchperfect.watchkitapp depollsoft.pitchperfect.private.watchkitapp] : []), 'Wrong App IDs registered')
    provisioned = $calls.select { |call| call.first == :match }.flat_map { |call| call.last[:app_identifier] }.uniq
    assert(provisioned == (app == 'pitchperfect' ? %w[depollsoft.pitchperfect depollsoft.pitchperfect.widget depollsoft.pitchperfect.watchkitapp depollsoft.pitchperfect.private.watchkitapp] : ['depollsoft.tagmaster']), 'Wrong profiles provisioned')
    [false, true].each do |existing|
      $existing_build = existing
      $store_version = nil
      $play_releases = nil
      $wear_releases = nil
      $play_tracks = nil
      $reject_capture = false
      $calls = []
      $lanes.fetch([:ios, :deploy_production]).call(app: app)
      assert($seen_identifier == "depollsoft.#{app}", 'Wrong store app')
      assert($version_query == {filter: {versionString: '2.0.9', platform: 'IOS'}, includes: 'build'}, 'Wrong review version query')
      upload = $calls.assoc(:upload_ios).last
      assert(upload[:app_version] == '2.0.9', 'Wrong iOS version')
      assert(upload[:submission_information] == {export_compliance_uses_encryption: false},
             'Missing confirmed export-compliance declaration')
      if existing
        assert(upload[:build_number] == '1800000000' && !upload.key?(:ipa), 'Retry must select the existing build without an IPA')
      else
        assert(upload[:ipa] == '/test/app.ipa' && !upload.key?(:build_number), 'New upload must select the IPA without build_number')
        assert($calls.assoc(:build_ios).last[:xcargs] == 'MARKETING_VERSION=2.0.9 CURRENT_PROJECT_VERSION=1800000000', 'Wrong version embedded in IPA')
      end
      assert(upload[:skip_binary_upload] == existing, 'Retry did not reuse build')
      assert(upload[:submit_for_review] && upload[:automatic_release] && upload[:overwrite_screenshots], 'Missing store submission/assets')
      unless existing
        identifiers = $calls.assoc(:match).last.fetch(:app_identifier)
        expected = app == 'pitchperfect' ? %w[depollsoft.pitchperfect depollsoft.pitchperfect.widget depollsoft.pitchperfect.watchkitapp] : ['depollsoft.tagmaster']
        assert(identifiers == expected, 'Signed wrong app or missed widget or watch app')
        signed = $calls.select { |call| call.first == :sign }.map { |call| call.last[:bundle_identifier] }
        assert(signed == expected, 'Did not sign every embedded bundle')
        assert($calls.assoc(:build_ios).last[:scheme] == app, 'Built wrong scheme')
      end
      assert(File.read(File.join(project, 'project.pbxproj')) == 'original project', 'Signing changes leaked')
      $calls = []
      $lanes.fetch([:android, :deploy_production]).call(app: app)
      assert($play_query == ["depollsoft.#{app}", 'test-only', 'production'], 'Wrong Play review query')
      if existing
        assert(!$calls.assoc(:build_android) && !$calls.assoc(:upload_android), 'Re-uploaded active Play build')
      else
        builds = $calls.select { |call| call.first == :build_android }.map(&:last)
        build = builds.last
        assert(build[:task] == ":#{app == 'tagmaster' ? 'TagMaster' : 'PitchPerfect'}:bundleRelease", 'Built wrong Gradle module')
        assert(build[:properties]['DEPOLLSOFT_RELEASE_APP'] == (app == 'tagmaster' ? 'TagMaster' : 'PitchPerfect'), 'Version override targets wrong app')
        assert(build[:properties]['DEPOLLSOFT_RELEASE_VERSION'] == '5.2.9', 'Android reused iOS version')
        uploads = $calls.select { |call| call.first == :upload_android }.map(&:last)
        upload = uploads.last
        assert(upload[:package_name] == "depollsoft.#{app}" && upload[:track] == 'production', 'Wrong Play target')
        assert(!upload[:skip_upload_metadata] && !upload[:skip_upload_screenshots], 'Skipped store assets')
        if app == 'pitchperfect'
          assert(uploads.map { |item| item[:track] } == ['wear:production', 'production'], 'Must submit watch before phone')
          assert(builds.first[:task] == ':PitchPerfectWear:bundleRelease', 'Missing watch build')
          assert(builds.first[:properties] == {
            'DEPOLLSOFT_RELEASE_APP' => 'PitchPerfectWear',
            'DEPOLLSOFT_RELEASE_VERSION' => '5.2.9',
            'DEPOLLSOFT_RELEASE_BUILD' => 1800000001,
          }, 'Wrong watch version or overlapping build number')
          assert(uploads.first[:aab].end_with?('PitchPerfectWear-release.aab'), 'Uploaded phone bundle to watch track')
        else
          assert(uploads.length == 1, 'Tag Master unexpectedly uploaded a watch build')
        end
      end
    end
    # Store accepted submission, then GitHub release-record publication failed.
    # A retry must return without uploading assets or submitting a second review.
    %w[WAITING_FOR_REVIEW IN_REVIEW ACCEPTED PENDING_APPLE_RELEASE PENDING_DEVELOPER_RELEASE
       PROCESSING_FOR_DISTRIBUTION READY_FOR_DISTRIBUTION].each do |state|
      $store_version = Struct.new(:app_version_state, :build).new(state, Struct.new(:version).new('1800000000'))
      $calls = []
      $lanes.fetch([:ios, :deploy_production]).call(app: app)
      assert($calls.all? { |call| call.first == :validate }, "Repeated iOS submission in #{state}")
    end
    $store_version.build.version = '1799999999'
    $calls = []
    begin
      $lanes.fetch([:ios, :deploy_production]).call(app: app)
      raise 'Accepted a different submitted build'
    rescue RuntimeError => error
      raise unless error.message.include?('submitted with a different build')
    end
    assert($calls.all? { |call| call.first == :validate }, 'Changed a different submitted build')
    $store_version.app_version_state = 'PREPARE_FOR_SUBMISSION'
    $calls = []
    $lanes.fetch([:ios, :deploy_production]).call(app: app)
    assert($calls.assoc(:upload_ios), 'Skipped an unsubmitted iOS build')

    %w[IN_REVIEW APPROVED_NOT_PUBLISHED PUBLISHED].each do |state|
      $play_releases = [play_release(state)]
      $calls = []
      $lanes.fetch([:android, :deploy_production]).call(app: app)
      assert($calls.all? { |call| call.first == :validate }, "Repeated Play submission in #{state}")
    end
    %w[DRAFT NOT_SENT_FOR_REVIEW NOT_APPROVED UNSPECIFIED].each do |state|
      $play_releases = [play_release(state)]
      $calls = []
      begin
        $lanes.fetch([:android, :deploy_production]).call(app: app)
        raise "Accepted unsubmitted Play build in #{state}"
      rescue RuntimeError => error
        raise unless error.message.include?('requires attention')
      end
      assert($calls.all? { |call| call.first == :validate }, 'Re-uploaded a rejected or unsubmitted Play build')
    end
    $play_releases = [play_release('PUBLISHED', 1799999999), play_release('IN_REVIEW', 1800000000, 'internal')]
    $calls = []
    $lanes.fetch([:android, :deploy_production]).call(app: app)
    assert($calls.assoc(:upload_android), 'Wrong track/build suppressed a production submission')
    $play_releases = [play_release('PUBLISHED', 220922001), play_release('DRAFT', 220925000)]
    $calls = []
    $lanes.fetch([:android, :deploy_production]).call(app: app)
    retained = $calls.assoc(:upload_android).last.fetch(:version_codes_to_retain)
    assert(retained.empty?, 'Retained obsolete watch bundle on phone track')
    $play_releases = [play_release('DRAFT', 220922001)]
    $calls = []
    $lanes.fetch([:android, :deploy_production]).call(app: app)
    assert($calls.assoc(:upload_android).last.fetch(:version_codes_to_retain).empty?, 'Reactivated an unpublished Wear build')
    if app == 'pitchperfect'
      $play_releases = [play_release('IN_REVIEW')]
      $wear_releases = []
      $calls = []
      $lanes.fetch([:android, :deploy_production]).call(app: app)
      assert($calls.select { |call| call.first == :upload_android }.map { |call| call.last[:track] } == ['wear:production'],
             'Retry of missing watch release changed accepted phone release')
      $wear_releases = [play_release('DRAFT', 1800000001, 'wear:production')]
      $calls = []
      begin
        $lanes.fetch([:android, :deploy_production]).call(app: app)
        raise 'Accepted a draft watch release'
      rescue RuntimeError => error
        raise unless error.message.include?('requires attention')
      end
      assert($calls.all? { |call| call.first == :validate }, 'Modified rejected watch release')
      $play_tracks = ['production']
      $calls = []
      begin
        $lanes.fetch([:android, :deploy_production]).call(app: app)
        raise 'Accepted missing Wear track'
      rescue RuntimeError => error
        raise unless error.message.include?('dedicated Wear OS')
      end
      assert($calls.all? { |call| call.first == :validate }, 'Built before checking required track')
      $play_tracks = nil
      $play_releases = []
      $wear_releases = []
      $fail_play_track = 'wear:production'
      $calls = []
      begin
        $lanes.fetch([:android, :deploy_production]).call(app: app)
        raise 'Swallowed failed watch submission'
      rescue RuntimeError => error
        raise unless error.message == 'Watch submission failed'
      end
      assert($calls.select { |call| call.first == :upload_android }.map { |call| call.last[:track] } == ['wear:production'],
             'Changed phone track after failed watch submission')
      $fail_play_track = nil
      $play_releases = []
      $wear_releases = []
      $commit_without_review = true
      $calls = []
      begin
        $lanes.fetch([:android, :deploy_production]).call(app: app)
        raise 'Recorded a release Play did not send for review'
      rescue RuntimeError => error
        raise unless error.message.include?('Play Console') && error.message.include?('wear:production build 1800000001') &&
                     error.message.include?('production build 1800000000')
      end
      uploads = $calls.select { |call| call.first == :upload_android }.map(&:last)
      assert(uploads.map { |upload| upload[:track] } == ['wear:production', 'production'], 'Skipped a track after Play refused review')
      assert(uploads.all? { |upload| upload[:rescue_changes_not_sent_for_review] && !upload[:changes_not_sent_for_review] },
             'Play lane must request review and fall back to a manual send only when Play refuses it')
      $commit_without_review = false
      $calls = []
      begin
        $lanes.fetch([:android, :deploy_production]).call(app: app)
        raise 'Accepted an unsent release on retry'
      rescue RuntimeError => error
        raise unless error.message.include?('Play Console')
      end
      assert($calls.all? { |call| call.first == :validate }, 'Re-uploaded a release waiting for a manual send')
      $wear_releases = [play_release('IN_REVIEW', 1800000001, 'wear:production')]
      $play_releases = [play_release('IN_REVIEW')]
      $calls = []
      $lanes.fetch([:android, :deploy_production]).call(app: app)
      assert($calls.all? { |call| call.first == :validate }, 'Re-uploaded after a manual send')
    end
    $reject_capture = true
    $calls = []
    begin
      $lanes.fetch([:ios, :deploy_production]).call(app: app)
      raise 'Accepted invalid capture'
    rescue RuntimeError => error
      raise unless error.message == 'Rejected capture'
    end
    assert($calls.all? { |call| call.first == :validate }, 'Store changed before capture validation')
  end
  # Verify optional Xcode CAS and pre-resolved SPM overrides pass through cleanly.
  begin
    $existing_build = false
    $store_version = nil
    $reject_capture = false
    # The first subscription needs a joint web submission. Only a submitted
    # version with the planned build may advance to release publication.
    path = File.join(directory, 'releases/pitchperfect/release.json')
    plan = JSON.parse(File.read(path))
    plan['platforms']['ios']['version'] = '3.3.0'
    File.write(path, JSON.generate(plan))
    $processed_build = Struct.new(:id, :app_version, :version, :uses_non_exempt_encryption)
                             .new('processed', '3.3.0', '1800000000', nil)
    def $processed_build.update(attributes:) = $calls << [:compliance, attributes]
    $store_version = Struct.new(:app_version_state, :build).new('PREPARE_FOR_SUBMISSION', nil)
    def $store_version.select_build(build_id:)
      $calls << [:select, build_id]
      self.build = $processed_build
    end
    $calls = []
    $next_state = 'READY_FOR_REVIEW'
    begin
      $lanes.fetch([:ios, :deploy_production]).call(app: 'pitchperfect')
      raise 'Published before web submission'
    rescue RuntimeError => error
      raise unless error.message.include?('with Remove Ads')
    end
    assert(!$calls.assoc(:upload_ios).last[:submit_for_review], 'Submitted app without subscription')
    assert($calls.assoc(:watch).last[:build_version] == '1800000000', 'Watching wrong build')
    assert($calls.assoc(:compliance).last == {usesNonExemptEncryption: false}, 'Missing export declaration')
    assert($calls.assoc(:select).last == 'processed', 'Missing build selection')
    $store_version.app_version_state = 'PREPARE_FOR_SUBMISSION'
    $next_state = 'WAITING_FOR_REVIEW'
    $lanes.fetch([:ios, :deploy_production]).call(app: 'pitchperfect')
    $calls = []
    $lanes.fetch([:ios, :deploy_production]).call(app: 'pitchperfect')
    assert(!$calls.assoc(:upload_ios), 'Resubmitted after web submission')
    $store_version = nil
    ENV['XCODE_CAS_PATH'] = '/tmp/xcode-cas'
    ENV['XCODE_SOURCE_PACKAGES_PATH'] = '/tmp/SourcePackages'
    ENV['XCODE_SKIP_PACKAGE_RESOLUTION'] = 'true'
    $calls = []
    $lanes.fetch([:ios, :deploy_production]).call(app: 'tagmaster')
    build = $calls.assoc(:build_ios).last
    assert(build[:xcargs].include?('COMPILATION_CACHE_ENABLE_CACHING=YES'), 'Missing CAS enable flag')
    assert(build[:xcargs].include?('COMPILATION_CACHE_CAS_PATH=/tmp/xcode-cas'), 'Missing CAS path')
    assert(build[:xcargs].include?('COMPILER_INDEX_STORE_ENABLE=NO'), 'Missing index store disable flag')
    assert(build[:cloned_source_packages_path] == '/tmp/SourcePackages', 'Wrong SourcePackages override')
    assert(build[:skip_package_dependencies_resolution] == true, 'Did not skip SPM resolution')
  ensure
    ENV.delete('XCODE_CAS_PATH')
    ENV.delete('XCODE_SOURCE_PACKAGES_PATH')
    ENV.delete('XCODE_SKIP_PACKAGE_RESOLUTION')
  end
end
puts 'PASS: isolated production targets, widget signing, store assets, retries, and capture gate'

Dir.mktmpdir('play-diagnostics-test-') do |directory|
  path = File.join(directory, 'failure.json')
  api_error_class = Class.new(StandardError) { attr_accessor :body }
  api_error = api_error_class.new('Server error')
  api_error.body = JSON.generate(error: {
    code: 500, message: 'Internal error', status: 'INTERNAL',
    details: [{reason: 'TEST_REASON', domain: 'androidpublisher', unknown: 'discard'}],
    request: 'discard',
  })
  wrapped = nil
  begin
    with_play_submission_diagnostics(path) do
      begin
        raise api_error
      rescue StandardError
        wrapped = RuntimeError.new('Fastlane summary')
        raise wrapped
      end
    end
  rescue StandardError => caught
    assert(caught.equal?(wrapped), 'Diagnostics replaced the original failure')
  end
  report = JSON.parse(File.read(path))
  assert(report['code'] == 500 && report['details'] == [{
    'reason' => 'TEST_REASON', 'domain' => 'androidpublisher',
  }], 'Lost structured Play error details')
  assert(!report.key?('request'), 'Saved request data')
  assert(with_play_submission_diagnostics(path) { :success } == :success, 'Changed successful submission')
  api_error.body = '<html>Unavailable</html>'
  begin
    with_play_submission_diagnostics(path) { raise api_error }
  rescue StandardError => caught
    assert(caught.equal?(api_error), 'Malformed API response hid the original error')
  end
end
puts 'PASS: Play diagnostics preserve errors and exclude request data'

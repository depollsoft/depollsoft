# Shared Fastlane production lanes. The caller selects one app and one platform.
require 'json'
require 'fileutils'
require 'shellwords'
require 'tmpdir'
require_relative 'play_diagnostics'
require_relative 'watch_app_id'

RELEASE_ROOT = File.expand_path('../..', __dir__)

def production_play_releases(package, key, track = 'production')
  require 'supply'
  Supply::Client.make_from_config(params: {json_key: key, timeout: 300})
    .list_track_release_summaries(package, track)
end

def production_play_tracks(package, key)
  require 'supply'
  client = Supply::Client.make_from_config(params: {json_key: key, timeout: 300})
  begin
    client.begin_edit(package_name: package)
    client.tracks.map(&:track)
  ensure
    client.abort_current_edit if client.current_edit
  end
end

def production_plan(options, platform)
  app = options[:app].to_s
  configs = JSON.parse(File.read(File.join(RELEASE_ROOT, 'scripts/release/apps.json')))
  UI.user_error!("Unknown release app: #{app}") unless configs.key?(app)
  plan = JSON.parse(File.read(File.join(RELEASE_ROOT, 'releases', app, 'release.json')))
  version = plan.fetch('platforms').fetch(platform)
  assets = File.expand_path(ENV.fetch('RELEASE_ASSETS'))
  sh(ENV.fetch('RELEASE_PYTHON', 'python3'), File.join(RELEASE_ROOT, 'scripts/release/release.py'), 'validate')
  sh(ENV.fetch('RELEASE_PYTHON', 'python3'), File.join(RELEASE_ROOT, 'scripts/release/capture.py'),
     '--app', app, '--platform', platform, '--output', assets, '--validate-only')
  sh(ENV.fetch('RELEASE_PYTHON', 'python3'), File.join(RELEASE_ROOT, 'scripts/release/release.py'),
     'export', '--app', app, '--platform', platform, '--output', assets)
  [app, configs.fetch(app), version, assets]
end

platform :ios do
  desc 'Create or repair production App Store profiles for one app'
  lane :provision_production do |options|
    app = options[:app].to_s
    configs = JSON.parse(File.read(File.join(RELEASE_ROOT, 'scripts/release/apps.json')))
    UI.user_error!("Unknown release app: #{app}") unless configs.key?(app)
    identifier = configs.fetch(app).fetch('bundle_id')
    identifiers = [identifier]
    identifiers.push("#{identifier}.widget", watch_app_identifier(identifier)) if app == 'pitchperfect'
    api_key = app_store_connect_api_key(
      key_id: ENV.fetch('APP_STORE_CONNECT_API_KEY_ID'),
      issuer_id: ENV.fetch('APP_STORE_CONNECT_API_ISSUER_ID'),
      key_content: ENV.fetch('APP_STORE_CONNECT_API_KEY_CONTENT'),
      is_key_content_base64: false,
    )
    ensure_watch_app_id(identifier) if app == 'pitchperfect'
    match(type: 'appstore', readonly: false, app_identifier: identifiers, api_key: api_key)
    next unless app == 'pitchperfect'

    # /deploy previews sign readonly too, and embed the private watch app.
    private_identifier = "#{identifier}.private"
    ensure_watch_app_id(private_identifier)
    match(type: 'appstore', readonly: false, app_identifier: [watch_app_identifier(private_identifier)], api_key: api_key)
  end

  desc 'Submit one production app with its reviewed metadata and live screenshots'
  lane :deploy_production do |options|
    app, config, version, assets = production_plan(options, 'ios')
    api_key = app_store_connect_api_key(
      key_id: ENV.fetch('APP_STORE_CONNECT_API_KEY_ID'),
      issuer_id: ENV.fetch('APP_STORE_CONNECT_API_ISSUER_ID'),
      key_content: ENV.fetch('APP_STORE_CONNECT_API_KEY_CONTENT'),
      is_key_content_base64: false,
    )
    identifier = config.fetch('bundle_id')
    store_app = Spaceship::ConnectAPI::App.find(identifier)
    UI.user_error!("App Store Connect app missing: #{identifier}") unless store_app
    lookup_version = lambda do
      store_app.get_app_store_versions(
        filter: {versionString: version.fetch('version'), platform: 'IOS'}, includes: 'build',
      ).first
    end
    store_version = lookup_version.call
    # Apple requires the first subscription and its group in the same web
    # submission as the app. Deliver submits only the app and rejects other items.
    first_subscription = config['first_subscription_version'] == version.fetch('version')
    web_step = "Submit #{app} #{version.fetch('version')} build #{version.fetch('build')} with Remove Ads " \
               "and its subscription group in App Store Connect, then rerun failed jobs."
    submitted_states = %w[WAITING_FOR_REVIEW IN_REVIEW ACCEPTED PENDING_APPLE_RELEASE
                          PENDING_DEVELOPER_RELEASE PROCESSING_FOR_DISTRIBUTION READY_FOR_DISTRIBUTION]
    if store_version && submitted_states.include?(store_version.app_version_state)
      unless store_version.build&.version.to_s == version.fetch('build').to_s
        UI.user_error!('This App Store version was submitted with a different build; choose a new version')
      end
      UI.success("#{app} version #{version.fetch('version')} build #{version.fetch('build')} is already submitted (#{store_version.app_version_state})")
      next
    end
    if first_subscription && store_version&.app_version_state == 'READY_FOR_REVIEW'
      UI.user_error!(web_step)
    end
    existing_build = store_app.get_builds(filter: {version: version.fetch('build').to_s}, includes: 'preReleaseVersion').first
    if existing_build && existing_build.app_version != version.fetch('version')
      UI.user_error!('This build number belongs to another App Store version; choose a new build number')
    end
    ipa = nil
    unless existing_build
      identifiers = [identifier]
      identifiers.push("#{identifier}.widget", watch_app_identifier(identifier)) if app == 'pitchperfect'
      match(type: 'appstore', readonly: true, app_identifier: identifiers, api_key: api_key)
      profiles = lane_context[SharedValues::MATCH_PROVISIONING_PROFILE_MAPPING]
      project = File.join(RELEASE_ROOT, 'iOS', app, "#{app}.xcodeproj")
      original = File.binread(File.join(project, 'project.pbxproj'))
      begin
        Dir.mktmpdir('production-signing-') do |directory|
          targets = [[app, identifier, File.join(RELEASE_ROOT, 'iOS', app, app, "#{app}.entitlements")]]
          if app == 'pitchperfect'
            targets << ['PitchPerfectWidget', "#{identifier}.widget",
                        File.join(RELEASE_ROOT, 'iOS/pitchperfect/PitchPerfectWidget/PitchPerfectWidget.entitlements')]
            # The watch app asks for no entitlements of its own.
            targets << [WATCH_APP_TARGET, watch_app_identifier(identifier), nil]
          end
          targets.each do |target, bundle, source|
            if source
              entitlements = File.join(directory, "#{target}.entitlements")
              File.write(entitlements, File.read(source).sub('<string>development</string>', '<string>production</string>'))
            end
            update_code_signing_settings(
              path: project, use_automatic_signing: false, team_id: '43AWMS3YJX',
              targets: [target], build_configurations: ['Release'],
              code_sign_identity: 'Apple Distribution', profile_name: profiles.fetch(bundle),
              bundle_identifier: bundle, entitlements_file_path: entitlements,
            )
          end
          xcargs = [
            "MARKETING_VERSION=#{version.fetch('version')}",
            "CURRENT_PROJECT_VERSION=#{version.fetch('build')}",
          ]
          cas_path = ENV['XCODE_CAS_PATH'].to_s.strip
          unless cas_path.empty?
            xcargs.concat([
              '-jobs 2',
              'COMPILER_INDEX_STORE_ENABLE=NO',
              'COMPILATION_CACHE_ENABLE_CACHING=YES',
              "COMPILATION_CACHE_CAS_PATH=#{Shellwords.escape(cas_path)}",
              'COMPILATION_CACHE_KEEP_CAS_DIRECTORY=YES',
            ])
          end
          source_packages = ENV['XCODE_SOURCE_PACKAGES_PATH'].to_s.strip
          source_packages = File.join(RELEASE_ROOT, 'build/release/SourcePackages') if source_packages.empty?
          build_options = {
            workspace: File.join(RELEASE_ROOT, 'iOS/iOS.xcworkspace'), scheme: app,
            export_method: 'app-store', export_team_id: '43AWMS3YJX',
            export_options: {provisioningProfiles: profiles.slice(*identifiers), manageAppVersionAndBuildNumber: false},
            xcargs: xcargs.join(' '),
            cloned_source_packages_path: source_packages,
            output_directory: File.join(RELEASE_ROOT, 'build/release/binaries', app), clean: true,
          }
          build_options[:skip_package_dependencies_resolution] = true if ENV['XCODE_SKIP_PACKAGE_RESOLUTION'] == 'true'
          ipa = build_app(**build_options)
        end
      ensure
        File.binwrite(File.join(project, 'project.pbxproj'), original)
      end
    end
    upload_to_app_store(
      api_key: api_key, app_identifier: identifier, app_version: version.fetch('version'),
      **(existing_build ? {build_number: version.fetch('build').to_s} : {ipa: ipa}),
      skip_binary_upload: !existing_build.nil?,
      metadata_path: File.join(assets, 'metadata'), screenshots_path: File.join(assets, 'screenshots'),
      overwrite_screenshots: true, force: true, run_precheck_before_submit: false,
      submission_information: {export_compliance_uses_encryption: false},
      submit_for_review: !first_subscription, automatic_release: true,
    )
    if first_subscription
      # With submit_for_review off, Deliver skips build selection and compliance.
      build = FastlaneCore::BuildWatcher.wait_for_build_processing_to_be_complete(
        app_id: store_app.id, platform: 'IOS', app_version: version.fetch('version'),
        build_version: version.fetch('build').to_s, timeout_duration: 1800,
        return_spaceship_testflight_build: false,
      )
      unless build.app_version == version.fetch('version') && build.version == version.fetch('build').to_s
        UI.user_error!('Processed build does not match the release plan')
      end
      build.update(attributes: {usesNonExemptEncryption: false}) if build.uses_non_exempt_encryption.nil?
      lookup_version.call.select_build(build_id: build.id)
      UI.important(web_step)
      # Allow time to submit in the browser. Never publish a record for an upload alone.
      20.times do
        sleep 30
        store_version = lookup_version.call
        break if submitted_states.include?(store_version.app_version_state)
      end
      unless submitted_states.include?(store_version.app_version_state) && store_version.build&.version == build.version
        UI.user_error!(web_step)
      end
    end
  end
end

platform :android do
  desc 'Publish one production app with its reviewed metadata and live screenshots'
  lane :deploy_production do |options|
    app, config, version, assets = production_plan(options, 'android')
    package = config.fetch('bundle_id')
    key = ENV.fetch('PLAY_SERVICE_ACCOUNT_JSON_PATH')
    targets = [{module: config.fetch('module'), track: 'production', build: version.fetch('build')}]
    if (wear = config['wear'])
      unless production_play_tracks(package, key).include?(wear.fetch('track'))
        UI.user_error!("Enable Pitch Perfect's dedicated Wear OS release track in Play Console before releasing")
      end
      # Submit the replacement watch build before removing the obsolete watch
      # bundle from the phone track. A retry checks each track independently.
      targets.unshift(module: wear.fetch('module'), track: wear.fetch('track'), build: version.fetch('build') + 1)
    end
    find_release = lambda do |target|
      production_play_releases(package, key, target[:track]).find do |item|
        item.track == target[:track] && Array(item.active_artifacts).any? do |artifact|
          artifact.version_code.to_i == target[:build]
        end
      end
    end
    # After a rejection Play refuses to send API edits for review; those
    # releases wait until the owner sends them from Play Console.
    unsent_message = lambda do |targets_unsent|
      builds = targets_unsent.map { |target| "#{target[:track]} build #{target[:build]}" }.join(', ')
      "Play #{builds} requires attention: committed without review because Play only accepts this submission " \
        'from Play Console. Send the changes for review in Play Console (Publishing overview), then re-run this job.'
    end
    pending = targets.reject do |target|
      release = find_release.call(target)
      if release
        accepted = %w[IN_REVIEW APPROVED_NOT_PUBLISHED PUBLISHED].map { |state| "RELEASE_LIFECYCLE_STATE_#{state}" }
        unless accepted.include?(release.release_lifecycle_state)
          if release.release_lifecycle_state == 'RELEASE_LIFECYCLE_STATE_NOT_SENT_FOR_REVIEW'
            UI.user_error!(unsent_message.call([target]))
          end
          UI.user_error!("Play #{target[:track]} build #{target[:build]} requires attention: #{release.release_lifecycle_state}")
        end
        UI.success("#{app} #{target[:track]} build #{target[:build]} is already submitted (#{release.release_lifecycle_state})")
        true
      else
        false
      end
    end
    pending.each do |target|
      %w[ANDROID_UPLOAD_KEYSTORE_PATH ANDROID_UPLOAD_KEYSTORE_PASSWORD ANDROID_UPLOAD_KEY_ALIAS ANDROID_UPLOAD_KEY_PASSWORD].each do |name|
        UI.user_error!("Missing #{name}") if ENV[name].to_s.empty?
      end
      ci = ENV['CI'] == 'true'
      gradle_options = {
        task: ":#{target[:module]}:bundleRelease",
        flags: ci ? '--no-daemon --build-cache --max-workers=2' : '--build-cache',
        project_dir: '.',
        properties: {
          'DEPOLLSOFT_RELEASE_APP' => target[:module],
          'DEPOLLSOFT_RELEASE_VERSION' => version.fetch('version'),
          'DEPOLLSOFT_RELEASE_BUILD' => target[:build],
        },
      }
      gradle_options[:system_properties] = {'org.gradle.jvmargs' => '-Xmx2g -XX:MaxMetaspaceSize=512m'} if ci
      gradle(**gradle_options)
      with_play_submission_diagnostics(File.join(RELEASE_ROOT, 'build/release/play-upload-error.json')) do
        upload_to_play_store(
          package_name: package, json_key: key, track: target[:track], release_status: 'completed',
          version_codes_to_retain: [],
          aab: File.join(RELEASE_ROOT, 'Android', target[:module],
                         'build/outputs/bundle/release', "#{target[:module]}-release.aab"),
          metadata_path: File.join(assets, 'metadata'), skip_upload_apk: true,
          skip_upload_metadata: false, skip_upload_images: false, skip_upload_screenshots: false,
          changes_not_sent_for_review: false, rescue_changes_not_sent_for_review: true,
        )
      end
    end
    unsent = pending.select do |target|
      find_release.call(target)&.release_lifecycle_state == 'RELEASE_LIFECYCLE_STATE_NOT_SENT_FOR_REVIEW'
    end
    UI.user_error!(unsent_message.call(unsent)) unless unsent.empty?
  end
end

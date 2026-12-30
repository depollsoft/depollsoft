# Pitch Perfect's Apple Watch app is embedded in the iPhone app and signed with a
# profile of its own. Match makes profiles but not App IDs, so register the App ID
# first, in the lanes that may change signing. Needs an App Store Connect API key.
WATCH_APP_TARGET = 'PitchPerfectWatch'

def watch_app_identifier(app_identifier) = "#{app_identifier}.watchkitapp"

def ensure_watch_app_id(app_identifier)
  identifier = watch_app_identifier(app_identifier)
  return if Spaceship::ConnectAPI::BundleId.find(identifier)

  Spaceship::ConnectAPI::BundleId.create(name: 'Pitch Perfect Watch App', platform: 'IOS', identifier: identifier)
  FastlaneCore::UI.success("Registered the watch app's App ID: #{identifier}")
end

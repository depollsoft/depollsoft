# Stop Pitch Perfect's iPhone app building and embedding its watch app, in this
# checkout only. The iPhone test job runs on a VM its simulator already fills; the
# watch app builds and tests in a job of its own, and previews build the two together.
require 'xcodeproj'

project = Xcodeproj::Project.open(File.expand_path('../../iOS/pitchperfect/pitchperfect.xcodeproj', __dir__))
phone = project.targets.find { |target| target.name == 'pitchperfect' } || abort('Missing pitchperfect target')
dependencies = phone.dependencies.select { |dependency| dependency.target&.name == 'PitchPerfectWatch' }
embeds = phone.copy_files_build_phases.select { |phase| phase.name == 'Embed Watch Content' }
abort('The watch app is not embedded as expected') unless dependencies.one? && embeds.one?
(dependencies + embeds).each(&:remove_from_project)
project.save

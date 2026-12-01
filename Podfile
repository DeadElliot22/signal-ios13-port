platform :ios, '13.0'

use_frameworks!

###
# OWS Pods
###

source 'https://cdn.cocoapods.org/'

pod 'SwiftProtobuf', ">= 1.14.0"

pod 'SignalCoreKit', git: 'https://github.com/signalapp/SignalCoreKit', testspecs: ["Tests"]
# pod 'SignalCoreKit', path: '../SignalCoreKit', testspecs: ["Tests"]

ENV['LIBSIGNAL_FFI_PREBUILD_CHECKSUM'] = '76d61ea2ac18848e0c29f1adbfd220b521bc728840eb2dc91cb71c49c6d91624'
pod 'LibSignalClient', git: 'https://github.com/signalapp/libsignal.git', tag: 'v0.42.0', testspecs: ["Tests"]
# pod 'LibSignalClient', path: '../libsignal-client', testspecs: ["Tests"]

pod 'blurhash', git: 'https://github.com/signalapp/blurhash', branch: 'signal-master'
# pod 'blurhash', path: '../blurhash'

ENV['RINGRTC_PREBUILD_CHECKSUM'] = '64dab5cf595ac03b5cb26d9859994575fff4818ba488039e45d040f57b1952a6'
pod 'SignalRingRTC', git: 'https://github.com/signalapp/ringrtc', tag: 'v2.39.2', inhibit_warnings: true
# pod 'SignalRingRTC', path: '../ringrtc', testspecs: ["Tests"]

pod 'GRDB.swift/SQLCipher'
# pod 'GRDB.swift/SQLCipher', path: '../GRDB.swift'

pod 'SQLCipher', git: 'https://github.com/signalapp/sqlcipher.git', tag: 'v4.5.6-f_barrierfsync'
# pod 'SQLCipher', path: '../sqlcipher'

###
# forked third party pods
###

# Forked for performance optimizations that are not likely to be upstreamed as they are specific
# to our limited use of Mantle
pod 'Mantle', git: 'https://github.com/signalapp/Mantle', branch: 'signal-master'
# pod 'Mantle', path: '../Mantle'

pod 'libPhoneNumber-iOS', git: 'https://github.com/signalapp/libPhoneNumber-iOS', branch: 'signal-master'
# pod 'libPhoneNumber-iOS', path: '../libPhoneNumber-iOS'

pod 'YYImage', git: 'https://github.com/signalapp/YYImage', :inhibit_warnings => true
pod 'YYImage/libwebp', git: 'https://github.com/signalapp/YYImage', :inhibit_warnings => true
pod 'libwebp', podspec: './ThirdParty/libwebp.podspec.json'
# pod 'YYImage', path: '../YYImage'
# pod 'YYImage/libwebp', path:'../YYImage'

###
# third party pods
####

pod 'Reachability', :inhibit_warnings => true

def ui_pods
  pod 'BonMot', inhibit_warnings: true
  pod 'PureLayout', :inhibit_warnings => true
  pod 'lottie-ios', :inhibit_warnings => true

  pod 'LibMobileCoin/CoreHTTP', git: 'https://github.com/signalapp/libmobilecoin-ios-artifacts', :commit => '345c49113e5d92e152517f17b605c9b8aef06dca', submodules: true
  pod 'MobileCoin/CoreHTTP', git: 'https://github.com/mobilecoinofficial/MobileCoin-Swift', tag: 'v6.0.0'
end

target 'Signal' do
  project 'Signal.xcodeproj', 'Debug' => :debug, 'Release' => :release

  # Pods only available inside the main Signal app
  pod 'SSZipArchive', podspec: 'ThirdParty/SSZipArchive.podspec'
  ui_pods

  target 'SignalTests' do
    inherit! :search_paths
  end

  target 'SignalPerformanceTests' do
    inherit! :search_paths
  end
end

# These extensions inherit all of the common pods

target 'SignalShareExtension' do
  ui_pods
end

target 'SignalUI' do
  ui_pods

  target 'SignalUITests' do
    inherit! :search_paths
  end
end

target 'SignalServiceKit' do
  pod 'CocoaLumberjack'
  pod 'MobileCoinMinimal', git: 'https://github.com/signalapp/MobileCoin-Swift.git', branch: 'charlesmchen/mobileCoinMinimal', testspecs: ["Tests"]
  # pod 'MobileCoinMinimal', path: '../MobileCoinMinimal', testspecs: ["Tests"]
  pod 'SAMKeychain'

  target 'SignalServiceKitTests' do
    inherit! :search_paths
  end
end

target 'SignalNSE' do
end

post_install do |installer|
  enable_strip(installer)
  enable_extension_support_for_purelayout(installer)
  configure_warning_flags(installer)
  configure_testable_build(installer)
  promote_minimum_supported_version(installer)
  disable_bitcode(installer)
  disable_armv7(installer)
  strip_valid_archs(installer)
  update_frameworks_script(installer)
  disable_non_development_pod_warnings(installer)
  fix_ringrtc_project_symlink(installer)
  copy_acknowledgements
  port_fix_module_search_paths(installer)
end

# PORT(iOS13): Xcode 16 does not hand a pod its dependencies' framework search paths,
# so Swift pods importing transitive pod modules fail with "no such module 'X'"
# (MobileCoinMinimal -> SwiftProtobuf, Logging, CocoaLumberjack). For every pod target,
# add the configuration build dir of each declared dependency.
def port_fix_module_search_paths(installer)
  installer.pods_project.targets.each do |target|
    dep_dirs = target.dependencies.map(&:target).compact.map(&:name).uniq
    dep_dirs = dep_dirs.map { |n| %("$(BUILD_DIR)/$(CONFIGURATION)$(EFFECTIVE_PLATFORM_NAME)/#{n}") }
    next if dep_dirs.empty?
    target.build_configurations.each do |config|
      %w[FRAMEWORK_SEARCH_PATHS SWIFT_INCLUDE_PATHS].each do |key|
        current = config.build_settings[key] || '$(inherited)'
        missing = dep_dirs.reject { |d| current.include?(d) }
        config.build_settings[key] = ([current] + missing).join(' ') if missing.any?
      end
    end
  end
end

def copy_acknowledgements
  targets = [
    'Signal',
    'SignalNSE',
    'SignalPerformanceTests',
    'SignalServiceKit',
    'SignalServiceKitTests',
    'SignalShareExtension',
    'SignalTests',
    'SignalUI',
    'SignalUITests'
  ]
  acknowledgements_files = targets.map do |target|
    "Pods/Target Support Files/Pods-#{target}/Pods-#{target}-Acknowledgements.plist"
  end

  def get_specifier_groups(acknowledgements_files)
    acknowledgements_files.map do |file|
      extract_cmd = ['plutil', '-extract', 'PreferenceSpecifiers', 'json', '-o', '-', file]

      io = IO.popen(extract_cmd, unsetenv_others: true, exception: true)
      result = JSON.parse(io.read)
      io.close
      status = $?
      raise status unless status.exitstatus == 0

      result
    end
  end

  def get_acknowledgements_specifiers(group)
    group[1...-1]
  end

  def write_output_file(specifiers)
    output_file = 'Signal/Settings.bundle/Acknowledgements.plist'
    output_json = JSON.dump(specifiers)
    system('plutil', '-create', 'xml1', output_file, exception: true)
    system('plutil', '-insert', 'PreferenceSpecifiers', '-json', output_json, '-append', output_file, exception: true)
  end

  specifier_groups = get_specifier_groups(acknowledgements_files)

  header_specifier = specifier_groups.first.first
  footer_specifier = specifier_groups.first.last
  all_acknowledgements_specifiers = specifier_groups.flat_map {|g| get_acknowledgements_specifiers(g)}

  cleaned_acknowledgements_specifiers = all_acknowledgements_specifiers
    .uniq {|s| s["Title"]}
    .sort_by {|s| s["Title"].downcase}
  final_specifiers = [header_specifier] + cleaned_acknowledgements_specifiers + [footer_specifier]

  write_output_file(final_specifiers)
end

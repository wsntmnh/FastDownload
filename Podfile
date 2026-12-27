platform :ios, '17.0'
target 'FastDownload' do
  use_frameworks! :linkage => :static
  pod 'MobileVLCKit', '3.7.5'
  target 'FastDownloadTests' do
    inherit! :search_paths
  end
end
post_install do |installer|
  installer.pods_project.targets.each do |t|
    t.build_configurations.each do |c|
      c.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = '17.0'
      c.build_settings['CODE_SIGNING_ALLOWED'] = 'NO'
    end
  end
end

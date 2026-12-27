platform :osx, '13.5'

use_frameworks!

target 'PlumeFrancaise' do
  pod 'FMDB'
  pod 'GCDWebServer', '~> 3.0'
end

target 'Tests' do
  pod 'FMDB'
end

post_install do |installer|
  installer.generated_projects.each do |project|
    project.targets.each do |target|
      target.build_configurations.each do |config|
        config.build_settings['MACOSX_DEPLOYMENT_TARGET'] = '13.5'
      end
    end
  end
end

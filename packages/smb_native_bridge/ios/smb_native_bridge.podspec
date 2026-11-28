Pod::Spec.new do |s|
  s.name             = 'smb_native_bridge'
  s.version          = '1.0.0'
  s.summary          = 'iOS native SMB2/3 bridge with EXIF header thumbnail extraction and lossless Photos saver.'
  s.description      = <<-DESC
Lightweight SMB2/3 client bridge backed by AMSMB2 (libsmb2), ImageIO hardware-accelerated thumbnailing,
Bonjour + LAN port 445 discovery, PHPhotoLibrary lossless saving, and Keychain credential storage.
                       DESC
  s.homepage         = 'https://github.com/local/photo-view-mobile'
  s.license          = { :type => 'MIT' }
  s.author           = { 'PhotoViewMobile' => 'dev@photoview.local' }
  s.source           = { :path => '.' }

  s.source_files     = 'smb_native_bridge/Sources/smb_native_bridge/**/*.swift'
  s.platform         = :ios, '15.0'
  s.swift_version    = '5.9'

  s.dependency 'Flutter'
  s.dependency 'AMSMB2'

  s.frameworks = 'Photos', 'ImageIO', 'Security', 'Network', 'UniformTypeIdentifiers'

  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386'
  }
end

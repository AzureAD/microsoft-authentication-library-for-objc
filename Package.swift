// swift-tools-version:5.9

import PackageDescription

let package = Package(
  name: "MSAL",
  platforms: [
        .macOS(.v14),.iOS(.v17),.visionOS(.v1)
  ],
  products: [
      .library(
          name: "MSAL",
          targets: ["MSAL"]),
  ],
  targets: [
      .binaryTarget(name: "MSAL", url: "https://github.com/AzureAD/microsoft-authentication-library-for-objc/raw/spm-1735543-1494a728-882c-596b-7b5c-9fa51f14f0ef-1-temp/MSAL.zip", checksum: "f556d4bbbd7256b0a0c8e574ff21fe36d862e487af3178bfebad57db8be19c47")
  ]
)

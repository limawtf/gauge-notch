// swift-tools-version: 6.0
// Copia vendorizada do DynamicNotchKit 1.1.0 (MIT, github.com/MrKai77/DynamicNotchKit).
// Motivo: o upstream usa @Entry e #Preview, macros cujo plugin (SwiftUIMacros/PreviewsMacros)
// so vem com o Xcode. So com Command Line Tools o build quebrava. Patches em PATCHES.md.
import PackageDescription

let package = Package(
    name: "DynamicNotchKit",
    platforms: [.macOS(.v13)],
    products: [.library(name: "DynamicNotchKit", targets: ["DynamicNotchKit"])],
    targets: [.target(name: "DynamicNotchKit", path: "Sources")]
)

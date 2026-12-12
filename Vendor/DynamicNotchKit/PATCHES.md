# DynamicNotchKit vendorizado

Origem: https://github.com/MrKai77/DynamicNotchKit tag 1.1.0 (commit cd0b3e5), licenca MIT (LICENSE).

Patches (so o necessario pra compilar com Command Line Tools, sem Xcode):

1. `Sources/DynamicNotchKit/Utility/EnvironmentValues+Extensions.swift`: `@Entry` virou
   `EnvironmentKey` explicito. O plugin `SwiftUIMacros` nao vem nas CLT.
2. `Sources/DynamicNotchKit/Views/NotchShape.swift`: `#Preview` removido (`PreviewsMacros`).
3. `Package.swift`: sem `swift-docc-plugin` e sem test target.
4. `Sources/DynamicNotchKit/Documentation.docc` removido (DocC + intro.mp4 de 5 MB). Nao entra no build.

Comportamento identico ao upstream. Pra atualizar: copiar `Sources/` da tag nova e reaplicar 1 e 2.

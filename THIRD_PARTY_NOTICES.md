# Third-party notices

## SwiftTerm

XTerm Pro includes a modified copy of [SwiftTerm 1.21.0](https://github.com/migueldeicaza/SwiftTerm/tree/222bb3b8dfeeb64ebc37873f5564e5fd241fcbb5) in `Vendor/Sources/SwiftTerm`. The [original MIT notice](Vendor/SwiftTerm-LICENSE.txt) covers SwiftTerm and credits its authors and predecessors. The app includes the same text in `Contents/Resources/SwiftTerm-LICENSE.txt`.

Local changes cover keyword highlighting, custom double-click word boundaries, an overridable macOS key-down handler, preserving terminal modes during font zoom, pasting reviewed text, working directory reports, character width, bulk insertion of ASCII prefixes in mixed text, compact scrollback rows, PTY descriptor handling and batching, and build identification. Preserve these changes and the upstream notice when updating SwiftTerm.

## Sparkle

XTerm Pro includes the signed, unmodified macOS framework from [Sparkle 2.11.0](https://github.com/sparkle-project/Sparkle/releases/tag/2.11.0). The release asset [Sparkle-for-Swift-Package-Manager.zip](https://github.com/sparkle-project/Sparkle/releases/download/2.11.0/Sparkle-for-Swift-Package-Manager.zip) is stored as `Vendor/Sparkle-2.11.0.zip` for offline builds. Its SHA-256 is `f5328479d1cc4474e22ee872b4bba05f1db736490aedf9edfa50cf07f98a6c15`.

The [Sparkle distribution notices](Vendor/Sparkle-LICENSE.txt) also ship in `Contents/Resources/Sparkle-LICENSE.txt`. The archive includes command-line release tools. Only the framework and its bundled helpers are embedded in the app.

## Wallpaper artwork

The 28 backgrounds in `Sources/Wallpapers` include eight solid sRGB colors and 20 illustrations and landscapes created for XTerm Pro using OpenAI image generation. The eight Genshin Impact portraits are unofficial fan art featuring Zhongli, the Raiden Shogun, Kaedehara Kazuha, Tartaglia, Hu Tao, Ganyu, Nahida and Furina. XTerm Pro is an independent project.

## Platform and test tools

The app uses the OpenSSH tools and libcurl provided by macOS. The integration suite uses separate Python packages and lrzsz in a local test environment. The release packages do not redistribute those tools or the Python environment.

## XTerm Pro

The original XTerm Pro code and documentation use MITNC-1.0 (`LicenseRef-MITNC-1.0`). See [LICENSE](LICENSE) in the repository or `Contents/Resources/XTermPro-LICENSE.txt` in the app. The [license template](https://github.com/the-shop/mitnc/blob/c60939f0d38bcd3368c16680de33d2cf96adb87a/LICENSE) comes from the-shop/mitnc. The upstream SwiftTerm terms above are unchanged.

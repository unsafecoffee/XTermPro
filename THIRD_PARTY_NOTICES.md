# Third-party notices

## SwiftTerm

XTerm Pro includes a modified copy of [SwiftTerm 1.21.0](https://github.com/migueldeicaza/SwiftTerm/tree/222bb3b8dfeeb64ebc37873f5564e5fd241fcbb5) in `Vendor/Sources/SwiftTerm`. The [original MIT notice](Vendor/SwiftTerm-LICENSE.txt) covers SwiftTerm and credits its authors and predecessors. The app includes the same text in `Contents/Resources/SwiftTerm-LICENSE.txt`.

Local changes cover keyword highlighting, pasting reviewed text, working directory reports, character width, PTY descriptor handling and build identification. Preserve these changes and the upstream notice when updating SwiftTerm.

## Platform and test tools

The app uses the OpenSSH tools and libcurl provided by macOS. The integration suite uses separate Python packages and lrzsz in a local test environment. The release packages do not redistribute those tools or the Python environment.

XTerm Pro's own license is in `LICENSE` in the repository and `Contents/Resources/XTermPro-LICENSE.txt` in the app.

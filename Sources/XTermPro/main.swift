import AppKit
import Foundation

let application = NSApplication.shared
let studio = Studio()
application.setActivationPolicy(.regular)
application.delegate = studio
application.run()

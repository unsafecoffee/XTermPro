// Link with the existing macOS debug module to create isolated interoperability
// fixtures using the shipping archive writer. No Catalog or user files are used.
import Foundation
@testable import XTermPro

guard CommandLine.arguments.count == 2 else { exit(2) }
let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let parent = Folder(name: "数据中心")
let group = Folder(name: "研发", parent: parent.id)
let account = Credential(name: "Fixture", login: Login(user: "ops", method: .password, remember: true))
var library = Library()
library.folders = [parent, group]
library.credentials = [account]
library.hosts = [
    XTermPro.Host(name: "研发服务", host: "node.example.invalid", port: "2222", folder: group.id,
                  credential: account.id, tags: "Web", favorite: true),
    XTermPro.Host(name: "文件服务器", host: "2001:db8::5", transport: .sftp, folder: parent.id,
                  login: Login(user: "files", method: .password))
]
var secrets = Secrets()
secrets[account.id] = "TEST-SECRET-DO-NOT-IMPORT"
for encrypted in [true, false] {
    var parts: Set<ArchivePart> = [.sessions, .folders, .recents]
    if encrypted { parts.insert(.credentials) }
    let snap = try Snapshot.capture(library, secrets: secrets, parts: parts, history: [], source: "Fixture")
    let dest = output.appendingPathComponent(encrypted ? "encrypted.xtp" : "portable.xtp")
    try ArchiveFile.write(snap, logKey: secrets.logKey,
                          protection: encrypted ? .password("fixture-测试") : .plain, url: dest)
}

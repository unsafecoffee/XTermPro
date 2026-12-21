import Foundation
import Testing

@testable import XTermPro

// Opt in with XTP_UI_PREPARE, also set by Scripts/lab window. The fixture and keys are ephemeral.
@Test(.enabled(if: Lab.enabled && ProcessInfo.processInfo.environment["XTP_UI_PREPARE"] == "1"))
func makeWindowFixture() throws {
    let lab = Lab()
    let root = lab.dir.appendingPathComponent("desktop")
    let catalog = Catalog(root: root)
    try Files.fm.copyItem(
        at: lab.dir.appendingPathComponent("known_hosts"), to: root.appendingPathComponent("known_hosts"))
    try Files.write(Data("XTerm Pro · UI test\n".utf8), to: root.appendingPathComponent("Local/自测.txt"))
    try Files.ensure(root.appendingPathComponent("Local/下载"))
    let login = Credential(name: "实验室共用账号", login: Login(user: "tester", method: .password, remember: true))
    #expect(try catalog.saveCredential(login, password: lab.read("password"), makeDefault: true))
    let a = Folder(name: "测试环境")
    let b = Folder(name: "存储")
    let group = Folder(name: "服务节点", parent: a.id)
    let list = [a, b, group]
    let port = try lab.read("port")
    let ftp = try lab.read("ftp")
    #expect(
        catalog.update {
            $0.folders = list
            $0.hosts = [
                Host(
                    name: "Web-01", host: "127.0.0.1", port: port, folder: group.id, credential: login.id, note: "隔离验证",
                    tags: "Linux,Web", color: "62c5ff", favorite: true),
                Host(
                    name: "Web-02", host: "127.0.0.1", port: port, folder: group.id, credential: login.id, note: "仅限本机",
                    tags: "Linux,Web", color: "A0A4F9"),
                Host(
                    name: "Archive-FTP", host: "127.0.0.1", port: ftp, transport: .ftp, folder: b.id,
                    credential: login.id),
            ]
            if ProcessInfo.processInfo.environment["XTP_LARGE_LIBRARY"] == "1" {
                for section in 1...10 {
                    let f = Folder(name: "模拟分组 \(section)")
                    $0.folders.append(f)
                    for number in 1...50 {
                        let id = (section - 1) * 50 + number
                        guard id <= 497 else { continue }
                        $0.hosts.append(
                            Host(
                                name: "节点-\(id)", host: "lab-\(id).invalid", folder: f.id, note: "上海机房 \(id)",
                                tags: "大规模检索,机柜\(section)"))
                    }
                }
            }
            $0.preferences["log.record"] = "1"
            $0.preferences["monitor"] = "1"
            $0.preferences["monitorInterval"] = "4"
            $0.preferences["confirmClose"] = "0"
        })
    #expect(catalog.issue == nil)
}

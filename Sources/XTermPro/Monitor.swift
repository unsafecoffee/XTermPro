import AppKit
import SwiftUI

enum MetricID: String, CaseIterable, Identifiable {
    case cpu, memory, disk, network, io, latency, gpu
    var id: Self { self }
    var title: String {
        switch self {
        case .cpu: return "CPU"
        case .memory: return L("内存", "Memory")
        case .disk: return L("根分区", "Root disk")
        case .network: return L("网络上下行", "Network I/O")
        case .io: return L("磁盘读写", "Disk I/O")
        case .latency: return L("SSH 延迟", "SSH latency")
        case .gpu: return "GPU"
        }
    }
    var rate: Bool { self == .network || self == .io }
    func value(_ sample: Sample) -> Double? {
        switch self {
        case .cpu: return sample.cpu
        case .memory: return sample.memory
        case .disk: return sample.disk
        case .network: return sample.up
        case .io: return sample.read
        case .latency: return sample.latency
        case .gpu: return sample.gpu
        }
    }
    func second(_ sample: Sample) -> Double? { self == .network ? sample.down : self == .io ? sample.write : nil }
    func formatted(_ number: Double?) -> String {
        guard let number else { return "—" }
        if rate { return Sample().rate(number) }
        return String(format: self == .latency ? "%.0f ms" : "%.0f%%", number)
    }
    func color(_ n: Double?, _ prefs: Preferences) -> Color {
        if [.cpu, .disk, .memory].contains(self), let n, prefs.enabled("thresholdColor"),
            n >= Double(prefs.number(rawValue + "Threshold", 1...100))
        {
            return .hot
        }
        return .ice
    }
}
struct Sparkline: View {
    let data: [Sample]
    let kind: MetricID
    var compact = false
    @Local private var cursor: CGFloat?
    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let values = data.compactMap { kind.value($0) } + data.compactMap { kind.second($0) }
            let maxValue = kind.rate || kind == .latency ? max(1, (values.max() ?? 1) * 1.15) : 100.0
            ZStack(alignment: .topLeading) {
                Canvas { ctx, size in
                    let length = max(1, data.count - 1)
                    for fraction in [0.0, 0.5, 1.0] {
                        var line = Path()
                        line.move(to: CGPoint(x: 0, y: size.height * fraction))
                        line.addLine(to: CGPoint(x: size.width, y: size.height * fraction))
                        ctx.stroke(line, with: .color(.line), style: StrokeStyle(lineWidth: 1, dash: [4, 5]))
                    }
                    func draw(_ key: (Sample) -> Double?, _ color: Color) {
                        var path = Path()
                        var last: CGPoint?
                        for (i, d) in data.enumerated() {
                            guard let v = key(d) else {
                                last = nil
                                continue
                            }
                            let pt = CGPoint(
                                x: size.width * Double(i) / Double(length), y: size.height * (1 - v / maxValue))
                            if last == nil { path.move(to: pt) } else { path.addLine(to: pt) }
                            last = pt
                        }
                        ctx.stroke(
                            path, with: .color(color),
                            style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
                        if let last {
                            ctx.fill(
                                Path(ellipseIn: CGRect(x: last.x - 2.5, y: last.y - 2.5, width: 5, height: 5)),
                                with: .color(color))
                        }
                    }
                    draw(kind.value, .ice)
                    if kind.rate { draw(kind.second, .hot) }
                }
                if values.isEmpty {
                    Text(L("等待有效采样", "Waiting for samples")).foregroundStyle(Color.muted).font(.caption).frame(
                        maxWidth: .infinity, maxHeight: .infinity)
                } else if let cursor, !data.isEmpty {
                    let index = Int((cursor / max(width, 1) * CGFloat(data.count - 1)).rounded()).clamped(
                        0...data.count - 1)
                    let point = data[index]
                    let label =
                        point.date.stamp("HH:mm:ss") + "  " + kind.formatted(kind.value(point))
                        + (kind.rate ? " / " + kind.formatted(kind.second(point)) : "")
                    Rectangle().fill(Color.muted.opacity(0.5)).frame(width: 1).offset(x: cursor)
                    Text(label).lineLimit(1).minimumScaleFactor(0.7).font(.caption).padding(4).background(
                        Color.chip, in: RoundedRectangle(cornerRadius: 4)
                    ).allowsHitTesting(false)
                } else if !compact {
                    Text(kind.formatted(maxValue)).font(.caption2).foregroundStyle(Color.muted).padding(.top, 3)
                }
            }.contentShape(Rectangle()).onContinuousHover { phase in
                if case .active(let location) = phase { cursor = location.x } else { cursor = nil }
            }
        }
    }
}
struct GaugeLine: View {
    var kind: MetricID
    var sample: Sample
    var options: Preferences
    var body: some View {
        let n = kind.value(sample)
        let tint = kind.color(n, options)
        VStack(spacing: 7) {
            HStack {
                Text(kind.title).fontWeight(.medium)
                Spacer()
                Text(kind.formatted(n)).monospacedDigit().foregroundStyle(tint)
            }
            GeometryReader { g in
                Capsule().fill(Color.line).overlay(alignment: .leading) {
                    Capsule().fill(tint).frame(width: g.size.width * (n ?? 0).clamped(0...100) / 100)
                }
            }.frame(height: 5)
        }.font(.system(size: 12))
    }
}
struct Inspector: View {
    @ObservedObject var desk: Desk
    @ObservedObject var tab: Session
    @ObservedObject var meter: Meter
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(L("主机监控", "Monitor")).fontWeight(.semibold)
                Spacer()
                Tool("arrow.clockwise", L("立即更新", "Refresh"), size: 23) { tab.sampleIfNeeded(force: true) }.disabled(
                    !tab.monitor || meter.loading)
                Tool("xmark", L("关闭", "Close"), size: 23) { desk.right = .none }
            }.padding(.horizontal, 13).frame(height: 38)
            Hairline()
            ScrollView {
                if tab.master != nil {
                    MetricDetail(tab: tab, meter: meter, compact: true).padding(15)
                } else {
                    Text(L("监控适用于 SSH 会话", "SSH connection required")).foregroundStyle(Color.muted).padding()
                }
            }
        }.background(Color.panel)
    }
}
struct MetricDetail: View {
    @ObservedObject var tab: Session
    @ObservedObject var meter: Meter
    var compact = false
    @Local var kind = MetricID.cpu
    @Local var last = 60
    var value: Sample { meter.latest }
    var history: [Sample] { Array(meter.samples.suffix(last)) }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(tab.title).font(.system(size: compact ? 14 : 18, weight: .semibold)).lineLimit(1)
                    Text(tab.displayHost?.address ?? "—").lineLimit(2).textSelection(.enabled).foregroundStyle(
                        Color.muted
                    ).font(.caption)
                }
                Spacer()
                if meter.loading { ProgressView().controlSize(.small) }
                Toggle(
                    "",
                    isOn: Binding(
                        get: { tab.monitor },
                        set: { v in
                            tab.monitorOverride = v
                            if v { tab.sampleIfNeeded(force: true) }
                        })
                ).toggleStyle(.switch).labelsHidden().controlSize(.small).help(
                    L("当前连接的监控开关", "Monitoring for this connection"))
            }
            if !tab.monitor {
                Hint(
                    L(
                        "开启后通过现有 SSH 连接读取系统指标。无需安装客户端。",
                        "Enable read-only metrics over this SSH connection. No agent needed."))
            } else {
                if let err = meter.error { Hint(err, warning: true) }
                if tab.nested { Hint(L("监控仍指向最初连接的服务器。", "Monitoring the original host."), warning: true) }
                HStack {
                    Text(meter.samples.last?.date.stamp("HH:mm:ss") ?? "—")
                    Text(
                        L(
                            "每 \(tab.prefs.number("monitorInterval",3...600)) 秒更新",
                            "Every \(tab.prefs.number("monitorInterval",3...600))s"))
                    Spacer()
                    if !compact {
                        Button(L("刷新", "Refresh")) { tab.sampleIfNeeded(force: true) }.buttonStyle(.plain)
                            .foregroundStyle(Color.ice)
                    }
                }.font(.caption).foregroundStyle(Color.muted)
                ForEach([MetricID.cpu, .memory, .disk]) { id in
                    Button {
                        kind = id
                    } label: {
                        GaugeLine(kind: id, sample: value, options: tab.prefs)
                    }.buttonStyle(.plain)
                }
                Hairline()
                HStack {
                    Picker("", selection: $kind) { ForEach(MetricID.allCases) { id in Text(id.title).tag(id) } }
                        .labelsHidden().controlSize(.small)
                    Picker("", selection: $last) {
                        ForEach([30, 60, 120, 360], id: \.self) { n in Text(L("\(n) 点", "\(n) pts")).tag(n) }
                    }.labelsHidden().controlSize(.small).frame(width: 81)
                }
                Sparkline(data: history, kind: kind, compact: compact).frame(height: compact ? 80 : 123)
                HStack {
                    Text(history.first?.date.stamp("HH:mm:ss") ?? "—")
                    Spacer()
                    Text(history.last?.date.stamp("HH:mm:ss") ?? "—")
                }.font(.caption2).foregroundStyle(Color.muted)
                stats
                if meter.samples.count == 1 {
                    Text(L("CPU 与速率需两次采样。", "CPU and rates require two samples.")).foregroundStyle(Color.muted).font(
                        .caption)
                }
            }
        }.font(.system(size: 12))
    }
    @ViewBuilder var stats: some View {
        stat("SSH", value.ping)
        stat(L("上行 / 下行", "Up / Down"), value.rate(value.up) + " / " + value.rate(value.down))
        stat(L("读 / 写", "Read / Write"), value.rate(value.read) + " / " + value.rate(value.write))
        stat(L("运行时间", "Uptime"), value.age)
        stat(L("负载", "Load"), value.load)
        stat(L("内存", "Memory"), value.memoryLabel)
        stat(L("磁盘", "Disk"), value.diskLabel)
        Hairline()
        Text(value.processor.nilIfEmpty ?? L("处理器信息不可用", "CPU model unavailable")).textSelection(.enabled)
        Text(value.system.nilIfEmpty ?? L("系统版本不可用", "OS unavailable")).textSelection(.enabled).foregroundStyle(
            Color.muted)
        if let gpu = value.gpu {
            stat("GPU", value.percent(gpu))
            stat(L("显存", "VRAM"), value.vramLabel)
        } else {
            Text(L("GPU 不可用，未检测到可读的 NVIDIA 指标。", "GPU unavailable. No readable NVIDIA metrics.")).font(.caption)
                .foregroundStyle(Color.muted)
        }
        if !value.top.isEmpty {
            Text(L("进程 · CPU% / 内存%", "Processes · CPU% / MEM%")).fontWeight(.semibold)
            Text(value.top.joined(separator: "\n")).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                .lineSpacing(4)
        }
    }
    func stat(_ key: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(key).foregroundStyle(Color.muted).fixedSize()
            Spacer(minLength: 3)
            Text(text.nilIfEmpty ?? "—").monospacedDigit().multilineTextAlignment(.trailing).textSelection(.enabled)
        }
    }
}
struct MonitorPage: View {
    @ObservedObject var desk: Desk
    @ObservedObject var store: Catalog
    @Local var query = ""
    @Local var selected: UUID?
    var eligible: [Session] {
        desk.studio.allSessions.filter {
            $0.live && $0.master != nil && ($0.displayHost?.searchIndex ?? "").containsText(query)
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 13) {
                Text(L("主机监控", "Host monitoring")).font(.system(size: 21, weight: .semibold))
                Text(L("\(eligible.count) 个 SSH 连接", "\(eligible.count) SSH connections")).foregroundStyle(Color.muted)
                Spacer()
                SearchBar(L("筛选主机", "Find hosts"), text: $query).frame(width: 220)
                Button(L("监控与告警设置", "Monitoring settings")) {
                    desk.settingsSection = "monitor"
                    desk.activate(.settings)
                }.buttonStyle(IceButton())
            }.padding(.horizontal, 22).frame(height: 65)
            Hairline()
            if eligible.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "waveform.path.ecg").font(.system(size: 36)).foregroundStyle(Color.ice)
                    Text(query.isEmpty ? L("暂无已连接的 SSH 主机", "No SSH connections") : L("没有匹配的连接", "No matches")).font(
                        .title3.weight(.medium))
                    Text(
                        L("连接后可逐台开启采集，查看资源变化和 SSH 延迟。", "Enable individual connections to see trends and SSH latency.")
                    ).foregroundStyle(Color.muted)
                    Button(L("返回终端", "Back to terminal")) { desk.activate(.terminal) }.buttonStyle(IceButton())
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    ScrollView {
                        LazyVStack(spacing: 9) {
                            ForEach(eligible) { tab in
                                MeterRow(
                                    tab: tab, meter: tab.meter, highlight: tab.id == (selected ?? eligible.first?.id)
                                )
                                .contentShape(Rectangle()).onTapGesture { selected = tab.id }
                                .onTapGesture(count: 2) {
                                    tab.desk?.activate(.terminal)
                                    tab.desk?.select(tab)
                                    tab.desk?.window?.makeKeyAndOrderFront(nil)
                                }
                            }
                        }.padding(16)
                    }
                    Hairline(vertical: true)
                    if let tab = eligible[id: selected] ?? eligible.first {
                        ScrollView {
                            MetricDetail(tab: tab, meter: tab.meter).id(tab.id).padding(20)
                        }.frame(width: 324).background(Color.panel)
                    }
                }
            }
        }
    }
}
struct MeterRow: View {
    @ObservedObject var tab: Session
    @ObservedObject var meter: Meter
    var highlight: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Circle().fill(Color.ice).frame(width: 7, height: 7)
                Text(tab.title).fontWeight(.medium).lineLimit(1)
                Text(tab.displayHost?.address ?? "").foregroundStyle(Color.muted).lineLimit(1)
                Spacer()
                Text(meter.latest.ping).foregroundStyle(Color.muted)
                Button(tab.monitor ? L("暂停", "Pause") : L("开启采集", "Enable")) {
                    tab.monitorOverride = !tab.monitor
                    if tab.monitor { tab.sampleIfNeeded(force: true) }
                }.buttonStyle(IceButton(compact: true))
            }
            if tab.monitor {
                HStack(spacing: 18) {
                    ForEach([MetricID.cpu, .memory, .disk]) { id in
                        GaugeLine(kind: id, sample: meter.latest, options: tab.prefs)
                    }
                }
                if let err = meter.error { Text(err).font(.caption).foregroundStyle(Color.hot) }
            }
        }.padding(15).background(Color.panel, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(highlight ? Color.ice : Color.line))
    }
}

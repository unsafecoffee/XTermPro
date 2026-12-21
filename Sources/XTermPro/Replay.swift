import AppKit
import SwiftTerm
import SwiftUI

struct ReplaySurface: NSViewRepresentable {
    let events: [LogEvent]
    var count: Int
    class Coordinator {
        var current = 0
        var key: UUID?
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> TerminalView {
        let v = TerminalView(
            frame: NSRect(x: 0, y: 0, width: 680, height: 300),
            font: .monospacedSystemFont(ofSize: 13, weight: .regular))
        v.nativeForegroundColor = NSColor(rgb: 0xE1EDFB)
        v.nativeBackgroundColor = NSColor(rgb: 0x0D1826)
        v.terminalDelegate = nil
        return v
    }
    func updateNSView(_ view: TerminalView, context: Context) {
        let c = context.coordinator
        let end = min(events.count, count)
        if c.current > end || c.key != events.first?.id || end - c.current > 3000 {
            view.feed(text: "\u{1B}c\u{1B}[2J\u{1B}[H")
            view.clearScrollback()
            c.current = max(0, end - 1500)
            c.key = events.first?.id
        }
        if end > c.current {
            var out = ""
            for v in events[c.current..<end] {
                // Replay has no PTY. Only SGR escapes are retained.
                out += Sanitize.safeColors(v.colorLine ?? v.value) + "\u{1B}[0m\r\n"
            }
            view.feed(text: out)
            c.current = end
        }
    }
}
struct Playback {
    var times: [Double] = []
    var duration: Double { times.last ?? 0 }
    init(_ list: [LogEvent], skip: Bool) {
        guard var prev = list.first?.when else { return }
        var current = 0.0
        for item in list {
            let elapsed = max(0, item.when.timeIntervalSince(prev))
            current += skip ? min(2, elapsed) : elapsed
            times.append(current)
            prev = item.when
        }
    }
    func index(at moment: Double) -> Int {
        var lo = 0
        var hi = times.count
        while lo < hi {
            let i = (lo + hi) / 2
            if times[i] <= moment { lo = i + 1 } else { hi = i }
        }
        return lo
    }
}
struct ReplayPane: View {
    let events: [LogEvent]
    @Local var playing = false
    @Local var skip = true
    @Local var speed = 1.0
    @Local var moment = 0.0
    @Local var timeline = Playback([], skip: true)
    @Local var timer: Timer?
    @Local var tick = Date()
    var body: some View {
        VStack(spacing: 0) {
            if events.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "play.rectangle").font(.largeTitle).foregroundStyle(SwiftUI.Color.muted)
                    Text(L("这份日志没有录制回放", "No recording for this log"))
                    Text(L("在设置中开启回放录制后，仅记录后续终端输出。", "Enable recording in Settings for future output."))
                        .foregroundStyle(SwiftUI.Color.muted)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ReplaySurface(events: events, count: timeline.index(at: moment)).allowsHitTesting(false)
                Hairline()
                HStack(spacing: 9) {
                    Tool(playing ? "pause.fill" : "play.fill", L("播放或暂停", "Play / pause"), tint: .ice) {
                        playing.toggle()
                        restartTimer()
                    }
                    Tool("goforward.10", L("快进 10 秒", "Forward 10 seconds")) {
                        moment = min(timeline.duration, moment + 10)
                    }
                    Text(prettyDuration(moment)).monospacedDigit()
                    Slider(value: $moment, in: 0...max(0.001, timeline.duration))
                    Text(prettyDuration(timeline.duration)).monospacedDigit()
                    Picker("", selection: $speed) {
                        ForEach([0.5, 1, 2, 4, 8, 16], id: \.self) { s in Text(String(format: "%g×", s)).tag(s) }
                    }.frame(width: 69).labelsHidden()
                    Toggle(L("跳过空闲", "Skip idle"), isOn: $skip)
                }.font(.system(size: 12)).controlSize(.small).padding(.horizontal, 10).frame(height: 47).background(
                    SwiftUI.Color.panel)
            }
        }
        .onAppear { timeline = Playback(events, skip: skip) }
        .onChange(of: skip) { _, _ in
            let index = timeline.index(at: moment)
            timeline = Playback(events, skip: skip)
            moment = index > 0 && index <= timeline.times.count ? timeline.times[index - 1] : 0
        }
        .onDisappear {
            timer?.invalidate()
            timer = nil
            playing = false
        }
    }
    func restartTimer() {
        timer?.invalidate()
        timer = nil
        guard playing else { return }
        if moment >= timeline.duration { moment = 0 }
        tick = Date()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 25, repeats: true) { t in
            let now = Date()
            moment = min(timeline.duration, moment + max(0, now.timeIntervalSince(tick)) * speed)
            tick = now
            if moment >= timeline.duration {
                playing = false
                t.invalidate()
            }
        }
    }
}

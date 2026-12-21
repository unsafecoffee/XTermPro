import Combine
import Foundation

struct Sample: Identifiable {
    let id = UUID()
    var date = Date()
    var cpu: Double?
    var memory: Double?
    var disk: Double?
    var latency: Double?
    var up: Double?
    var down: Double?
    var read: Double?
    var write: Double?
    var uptime: Double?
    var gpu: Double?
    var vram: Double?
    var load = ""
    var processor = ""
    var system = ""
    var top = [String]()
    var memoryLabel = ""
    var diskLabel = ""
    var vramLabel = ""
    var counters = [String: [Double]]()
    func percent(_ v: Double?) -> String { v.map { String(format: "%.0f%%", $0) } ?? "—" }
    func rate(_ v: Double?) -> String { v.map { bytes(Int64($0.clamped(0...1e17))) + "/s" } ?? "—" }
    var ping: String { latency.map { String(format: "%.0f ms", $0) } ?? "—" }
    var age: String {
        guard let secs = uptime else { return "—" }
        let s = Int(secs.clamped(0...1e12))
        return "\(s/86400)d \(s%86400/3600)h \(s%3600/60)m"
    }
    static func parse(_ text: String, prior: Self? = nil, now: Date = Date()) -> Self {
        var item = Self(date: now)
        for row in text.split(whereSeparator: \.isNewline) {
            let parts = row.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard parts.count > 2, parts[0] == "XT" else { continue }
            let key = parts[1]
            let value = parts[2].clean.cut(140)
            let nums = parts.dropFirst(2).compactMap { Double($0.clean) }.filter {
                $0.isFinite && $0 >= 0 && $0 <= 1e19
            }
            func rate(_ index: Int) -> Double? {
                guard let prior, let old = prior.counters[key], index < old.count, index < nums.count,
                    nums[index] >= old[index]
                else { return nil }
                return (nums[index] - old[index]) / max(0.2, now.timeIntervalSince(prior.date))
            }
            func usage(_ used: Double, _ total: Double) -> Double? {
                total > 0 ? (100 * used / total).clamped(0...100) : nil
            }
            func pair(_ a: Double, _ b: Double, _ factor: Double = 1024) -> String {
                bytes(Int64((a * factor).clamped(0...1e17))) + " / " + bytes(Int64((b * factor).clamped(0...1e17)))
            }
            switch key {
            case "CPU" where nums.count == 2:
                item.counters[key] = nums
                if let total = rate(0), let idle = rate(1) { item.cpu = usage(total - idle, total) }
            case "MEM" where nums.count == 2:
                item.memory = usage(nums[0] - nums[1], nums[0])
                item.memoryLabel = pair(nums[0] - nums[1], nums[0])
            case "DISK" where nums.count == 2:
                item.disk = usage(nums[1], nums[0])
                item.diskLabel = pair(nums[1], nums[0])
            case "GPU" where nums.count >= 3:
                item.gpu = nums[0].clamped(0...100)
                item.vram = usage(nums[1], nums[2])
                item.vramLabel = pair(nums[1], nums[2], 1_048_576)
            case "NET":
                item.counters[key] = nums
                item.down = rate(0)
                item.up = rate(1)
            case "IO":
                item.counters[key] = nums
                item.read = rate(0)
                item.write = rate(1)
            case "LOAD": item.load = value
            case "UP": item.uptime = nums.first
            case "OS": item.system = value
            case "MODEL": item.processor = value
            case "TOP": if item.top.count < 5 { item.top.append(value) }
            default: break
            }
        }
        return item
    }
}

enum Probe {
    static let script = #"""
        # xtp-stats
        export LC_ALL=C
        if [ -r /proc/stat ]; then
          awk '/^cpu / {s=0;for(i=2;i<=9;i++)s+=$i;printf "XT|CPU|%.0f|%.0f\n",s,$5+$6;exit}' /proc/stat
          awk '/^MemTotal:/ {t=$2} /^MemAvailable:/ {a=$2} END {if(t && a)print "XT|MEM|"t"|"a}' /proc/meminfo
          awk 'NR>2 && $1!="lo:" {r+=$2;w+=$10} END {printf "XT|NET|%.0f|%.0f\n",r,w}' /proc/net/dev
          awk '$3~/^(sd[a-z]+|vd[a-z]+|xvd[a-z]+|nvme[0-9]+n[0-9]+|mmcblk[0-9]+)$/ {r+=$6;w+=$10;ok=1} END{if(ok) printf "XT|IO|%.0f|%.0f\n",r*512,w*512}' /proc/diskstats
          awk '{print "XT|UP|"$1}' /proc/uptime
          awk '{print "XT|LOAD|"$1"  "$2"  "$3}' /proc/loadavg
          awk -F: '/^processor/{c++}/^model name/{m=$2}END{if(c)print "XT|MODEL|"m" · "c" CPU"}' /proc/cpuinfo
          ps -eo comm=,pcpu=,pmem= --sort=-pcpu 2>/dev/null | head -5 | awk '{print "XT|TOP|"$0}'
          if command -v nvidia-smi >/dev/null; then
            nvidia-smi --query-gpu=utilization.gpu,memory.used,memory.total --format=csv,noheader,nounits 2>/dev/null | head -1 | awk -F, '{print "XT|GPU|"$1"|"$2"|"$3}'
          fi
        fi
        df -Pk / | awk 'NR==2{print "XT|DISK|"$2"|"$3}'
        printf 'XT|OS|%s %s\n' "$(awk -F= '/^PRETTY_NAME/{gsub(/"/,"",$2);print $2;exit}' /etc/os-release 2>/dev/null)" "$(uname -sr)"
        """#
    static let assets = #"""
        export LC_ALL=C
        for name in sys_vendor product_name product_serial; do
            f="/sys/class/dmi/id/$name"
            if [ -r "$f" ]; then printf '%s|%s\n' "$name" "$(head -1 "$f")"; fi
        done
        awk -F: '/^model name/{print "cpu|"$2;exit}' /proc/cpuinfo
        awk '/MemTotal/{printf "memory|%.1f GiB\n",$2/1048576;exit}' /proc/meminfo
        lsblk -dn -o NAME,SIZE,TYPE,MODEL 2>/dev/null | awk '$3=="disk"{print "disk|"$0}'
        """#
    static func assetFields(_ text: String) -> [String: String] {
        let map = [
            "sys_vendor": "vendor", "product_name": "model", "product_serial": "serial", "cpu": "cpu",
            "memory": "memory", "disk": "disk",
        ]
        var fields = [String: String]()
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "|", maxSplits: 1).map(String.init)
            guard parts.count == 2, let key = map[parts[0]], !parts[1].clean.isEmpty else { continue }
            let item = parts[1].clean.cut(180)
            fields[key] = fields[key].map { $0 + ", " + item } ?? item
        }
        return fields
    }
}
final class Meter: ObservableObject {
    @Published var samples: [Sample] = []
    @Published var error: String?
    @Published var loading = false
    private var token = UUID()
    private var triggered = Set<String>()
    var notify: ((String, String) -> Void)?
    var latest: Sample { samples.last ?? Sample() }
    func reset() {
        token = UUID()
        samples = []
        error = nil
        loading = false
        triggered = []
    }
    func refresh(_ master: SSHMaster, _ prefs: Preferences) {
        guard !loading, master.connected else { return }
        loading = true
        let prior = samples.last
        let taskID = token
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = Result { () throws -> Sample in
                let tick = ProcessInfo.processInfo.systemUptime
                let check = try master.execute(":", timeout: 8)
                let ms = (ProcessInfo.processInfo.systemUptime - tick) * 1000
                var sample = Sample.parse(try master.execute(Probe.script, timeout: 14).checked().text, prior: prior)
                if check.code == 0 { sample.latency = ms }
                guard !sample.system.isEmpty || sample.disk != nil else {
                    throw Failure(L("暂不支持此系统的采集方式", "Metrics unavailable on this platform"))
                }
                return sample
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.token == taskID else { return }
                self.loading = false
                switch result {
                case .success(let item):
                    self.error = nil
                    self.samples = Array((self.samples + [item]).suffix(360))
                    let limits: [(String, Double?)] = [("cpu", item.cpu), ("disk", item.disk), ("memory", item.memory)]
                    for (key, value) in limits {
                        if let value, value >= Double(prefs.number(key + "Threshold", 1...100)) {
                            if self.triggered.insert(key).inserted && prefs.enabled("monitorAlerts") {
                                self.notify?(master.host.title, "\(key.uppercased()) · \(Int(value))%")
                            }
                        } else {
                            self.triggered.remove(key)
                        }
                    }
                case .failure(let err): self.error = err.localizedDescription
                }
            }
        }
    }
}

import SwiftUI
import Darwin
import IOKit
import IOKit.ps

// MARK: - 采样器

/// 每秒采一次 CPU / 内存 / 磁盘 / GPU / 温度，保留最近 90 个采样点做曲线。
///
/// 全部走本机系统接口，不发任何网络请求：
/// - CPU：`host_statistics(HOST_CPU_LOAD_INFO)` 的 tick 差值
/// - 内存：`host_statistics64(HOST_VM_INFO64)` + `physicalMemory`
/// - 磁盘：容量走 `volumeAvailableCapacityForImportantUsage`，读写速率走
///   IOKit `IOBlockStorageDriver` 的 `Statistics`（`Bytes (Read)/(Write)`）差值
/// - GPU：IOKit `IOAccelerator` 的 `PerformanceStatistics["Device Utilization %"]`
/// - 温度：AppleSMC（`sp78` 定点温度键），机器没暴露传感器时退化为「热压力」
@MainActor
final class SystemMonitor: ObservableObject {
    static let shared = SystemMonitor()

    struct Sample: Identifiable {
        let id = UUID()
        let at: Date
        let cpu: Double        // 0…1
        let memory: Double     // 0…1
        let disk: Double       // 0…1
        let readRate: Double   // B/s
        let writeRate: Double  // B/s
    }

    struct SensorTemp: Identifiable {
        let id: String
        let label: String      // CPU / GPU / 电池 / 机身
        let key: String
        let celsius: Double
    }

    struct FanSpeed: Identifiable {
        let id: String
        let label: String
        let rpm: Double
        let key: String
    }

    struct BatteryInfo: Equatable {
        var percent: Int
        var charging: Bool
        var externalPower: Bool
        var timeLeft: Int?          // 分钟；充满时为空
        var cycleCount: Int?
        var celsius: Double?
    }

    struct BluetoothInfo: Equatable {
        var powered: Bool
        var devices: [String]       // 已配对设备名
        var connected: [String]     // 当前连着的
    }

    struct VolumeInfo: Identifiable, Equatable {
        var id: String { mount }
        let mount: String
        let name: String
        let used: UInt64
        let total: UInt64
    }

    struct ProcInfo: Identifiable, Equatable {
        var id: Int32 { pid }
        let pid: Int32
        let name: String
        let cpu: Double             // 百分比
        let rss: UInt64             // 字节
    }

    struct GPUDetail: Equatable {
        var utilization: Double
        var renderer: Double?
        var tiler: Double?
        var usedMemory: UInt64?
    }

    @Published private(set) var cpu: Double = 0
    @Published private(set) var userCPU: Double = 0
    @Published private(set) var sysCPU: Double = 0
    @Published private(set) var memoryUsed: UInt64 = 0
    @Published private(set) var memoryTotal: UInt64 = 0
    @Published private(set) var diskUsed: UInt64 = 0
    @Published private(set) var diskTotal: UInt64 = 0
    @Published private(set) var diskReadRate: Double = 0
    @Published private(set) var diskWriteRate: Double = 0
    @Published private(set) var gpu: Double? = nil
    @Published private(set) var gpuDetail: GPUDetail? = nil
    @Published private(set) var sensors: [SensorTemp] = []
    @Published private(set) var fans: [FanSpeed] = []
    /// 网络实时速率（所有物理网卡合计）与最忙的那张网卡。
    @Published private(set) var netInRate: Double = 0
    @Published private(set) var netOutRate: Double = 0
    @Published private(set) var netInterface: String = ""
    /// 每核占用（0…1），按 CPU 编号排列。
    @Published private(set) var perCore: [Double] = []
    @Published private(set) var loadAverage: (one: Double, five: Double, fifteen: Double)? = nil
    @Published private(set) var battery: BatteryInfo? = nil
    @Published private(set) var bluetooth: BluetoothInfo? = nil
    @Published private(set) var volumes: [VolumeInfo] = []
    @Published private(set) var topProcesses: [ProcInfo] = []
    @Published private(set) var processesNote = ""
    /// `pmset -g therm` 的 CPU_Speed_Limit（100 = 没被降频）。SMC 拿不到温度时用它反映热压力。
    @Published private(set) var speedLimit: Int? = nil
    @Published private(set) var history: [Sample] = []
    @Published private(set) var cores: Int = ProcessInfo.processInfo.processorCount

    /// 最高温度（没有传感器时为空，界面显示热压力）。
    var hottest: SensorTemp? { sensors.max { $0.celsius < $1.celsius } }
    var cpuTemp: Double? { sensors.first { $0.label == "CPU" }?.celsius }
    var gpuTemp: Double? { sensors.first { $0.label == "GPU" }?.celsius }

    private var timer: Timer?
    private var lastTicks: (user: UInt32, system: UInt32, idle: UInt32, nice: UInt32)?
    private var gpuProbe = GPUSampler()
    private let smc = SMCSampler()
    private var lastDisk: (read: UInt64, write: UInt64, at: Date)?
    private var lastThermAt = Date.distantPast
    private var lastNet: (inBytes: UInt64, outBytes: UInt64, at: Date)?
    private var lastSlowAt = Date.distantPast
    private var samplingProcesses = false
    private var samplingBluetooth = false
    private var lastBTAt = Date.distantPast

    var memoryText: String { "\(bytes(memoryUsed)) / \(bytes(memoryTotal))" }
    var diskText: String { "\(bytes(diskUsed)) / \(bytes(diskTotal))" }
    var memoryFreeText: String { bytes(memoryTotal &- memoryUsed) }
    var diskFreeText: String { bytes(diskTotal &- diskUsed) }

    var readRateText: String { rate(diskReadRate) }
    var writeRateText: String { rate(diskWriteRate) }
    var netInText: String { rate(netInRate) }
    var netOutText: String { rate(netOutRate) }

    func start() {
        guard timer == nil else { return }
        sample()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sample() }
        }
        if let timer { RunLoop.main.add(timer, forMode: .common) }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func sample() {
        let t = cpuTicks()
        if let last = lastTicks, let t {
            let du = Double(t.user &- last.user)
            let ds = Double(t.system &- last.system)
            let di = Double(t.idle &- last.idle)
            let dn = Double(t.nice &- last.nice)
            let total = du + ds + di + dn
            if total > 0 {
                userCPU = (du + dn) / total
                sysCPU = ds / total
                cpu = min(max(1 - di / total, 0), 1)
            }
        }
        lastTicks = t

        memoryTotal = ProcessInfo.processInfo.physicalMemory
        memoryUsed = Self.usedMemory(total: memoryTotal)
        if let (used, total) = Self.diskUsage() {
            diskUsed = used
            diskTotal = total
        }
        updateDiskRates()
        gpu = gpuProbe.utilization()
        gpuDetail = gpuProbe.detail()
        sensors = smc.readTemperatures()
        fans = smc.readFans()
        perCore = perCoreUsage()
        loadAverage = Self.loadAverages()
        updateNetworkRates()
        updateSpeedLimit()
        updateSlowStats()

        let sample = Sample(at: Date(),
                            cpu: cpu,
                            memory: memoryTotal == 0 ? 0 : Double(memoryUsed) / Double(memoryTotal),
                            disk: diskTotal == 0 ? 0 : Double(diskUsed) / Double(diskTotal),
                            readRate: diskReadRate,
                            writeRate: diskWriteRate)
        history.append(sample)
        if history.count > 90 { history.removeFirst(history.count - 90) }
    }

    // MARK: 系统接口

    private func cpuTicks() -> (user: UInt32, system: UInt32, idle: UInt32, nice: UInt32)? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return nil }
        return (info.cpu_ticks.0, info.cpu_ticks.1, info.cpu_ticks.2, info.cpu_ticks.3)
    }

    private static func usedMemory(total: UInt64) -> UInt64 {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        let page = UInt64(vm_kernel_page_size)
        // 与「活动监视器」口径对齐：已用 = 匿名页(扣除可清除) + 固连 + 压缩。
        // 不算 inactive——那部分是可回收的文件缓存，算进去会让 34 GB 机器常显 99%。
        let internalPages = UInt64(stats.internal_page_count) * page
        let wired = UInt64(stats.wire_count) * page
        let compressed = UInt64(stats.compressor_page_count) * page
        let purgeable = UInt64(stats.purgeable_count) * page
        let anonymous = internalPages > purgeable ? internalPages - purgeable : internalPages
        let used = anonymous + wired + compressed
        return min(used, total)
    }

    private static func diskUsage() -> (UInt64, UInt64)? {
        let url = URL(fileURLWithPath: "/")
        guard let values = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]),
              let total = values.volumeTotalCapacity,
              let free = values.volumeAvailableCapacityForImportantUsage else { return nil }
        let totalBytes = UInt64(total)
        let freeBytes = UInt64(max(free, 0))
        return (totalBytes > freeBytes ? totalBytes - freeBytes : 0, totalBytes)
    }

    /// 磁盘读写速率：所有块设备的累计字节数求和后做差，再除以真实间隔。
    /// `pmset -g therm` 里的 CPU_Speed_Limit：100 表示没被热压力降频，
    /// 低于 100 就是系统在限速。10 秒读一次，起进程的开销可忽略。
    private func updateSpeedLimit() {
        let now = Date()
        guard now.timeIntervalSince(lastThermAt) > 10 else { return }
        lastThermAt = now
        Task.detached(priority: .utility) { [weak self] in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
            proc.arguments = ["-g", "therm"]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = FileHandle.nullDevice
            guard (try? proc.run()) != nil else { return }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard let text = String(data: data, encoding: .utf8) else { return }
            var limit: Int?
            for line in text.split(separator: "\n") where line.contains("CPU_Speed_Limit") {
                let parts = line.split(separator: "=")
                guard parts.count == 2 else { continue }
                limit = Int(parts[1].trimmingCharacters(in: .whitespaces))
            }
            guard let value = limit else { return }
            await MainActor.run { self?.speedLimit = value }
        }
    }

    private func updateDiskRates() {
        guard let (read, write) = Self.blockStorageBytes() else { return }
        let now = Date()
        defer { lastDisk = (read, write, now) }
        guard let last = lastDisk else { return }
        let dt = now.timeIntervalSince(last.at)
        guard dt > 0.2 else { return }
        let dr = read >= last.read ? Double(read - last.read) : 0
        let dw = write >= last.write ? Double(write - last.write) : 0
        // 轻微平滑，避免单帧抖动看不出趋势。
        diskReadRate = diskReadRate * 0.35 + (dr / dt) * 0.65
        diskWriteRate = diskWriteRate * 0.35 + (dw / dt) * 0.65
    }

    /// 累计读/写字节（所有 IOBlockStorageDriver 之和）。
    nonisolated private static func blockStorageBytes() -> (UInt64, UInt64)? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault,
                                           IOServiceMatching("IOBlockStorageDriver"),
                                           &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }

        var totalRead: UInt64 = 0
        var totalWrite: UInt64 = 0
        var found = false
        var entry = IOIteratorNext(iterator)
        while entry != 0 {
            if let prop = IORegistryEntryCreateCFProperty(entry, "Statistics" as CFString,
                                                          kCFAllocatorDefault, 0),
               let dict = prop.takeRetainedValue() as? [String: Any] {
                let r = (dict["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
                let w = (dict["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
                totalRead += r
                totalWrite += w
                found = true
            }
            IOObjectRelease(entry)
            entry = IOIteratorNext(iterator)
        }
        return found ? (totalRead, totalWrite) : nil
    }

    // MARK: 网络 / 每核 / 电池 / 蓝牙 / 卷 / 进程

    /// 所有物理网卡的累计收发字节（排除 lo0 与本机虚拟接口）。
    nonisolated private static func netBytes() -> (inB: UInt64, outB: UInt64, busiest: String)? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(first) }
        var totalIn: UInt64 = 0
        var totalOut: UInt64 = 0
        var busiest = ""
        var busiestBytes: UInt64 = 0
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let p = ptr {
            defer { ptr = p.pointee.ifa_next }
            let ifa = p.pointee
            guard let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK),
                  let raw = ifa.ifa_data else { continue }
            let name = String(cString: ifa.ifa_name)
            if name == "lo0" || name.hasPrefix("utun") || name.hasPrefix("awdl") || name.hasPrefix("llw") {
                continue
            }
            let d = raw.assumingMemoryBound(to: if_data.self).pointee
            let inB = UInt64(d.ifi_ibytes)
            let outB = UInt64(d.ifi_obytes)
            totalIn += inB
            totalOut += outB
            if inB + outB > busiestBytes {
                busiestBytes = inB + outB
                busiest = name
            }
        }
        guard totalIn + totalOut > 0 else { return nil }
        return (totalIn, totalOut, busiest)
    }

    private func updateNetworkRates() {
        guard let now = Self.netBytes() else { return }
        let at = Date()
        defer { lastNet = (now.inB, now.outB, at) }
        netInterface = now.busiest
        guard let last = lastNet else { return }
        let dt = at.timeIntervalSince(last.at)
        guard dt > 0.2 else { return }
        let din = now.inB >= last.inBytes ? Double(now.inB - last.inBytes) : 0
        let dout = now.outB >= last.outBytes ? Double(now.outB - last.outBytes) : 0
        netInRate = netInRate * 0.3 + (din / dt) * 0.7
        netOutRate = netOutRate * 0.3 + (dout / dt) * 0.7
    }

    /// 每核占用：与总 CPU 同一套 tick 差值口径。
    private var lastCore: [(u: UInt32, s: UInt32, i: UInt32, n: UInt32)] = []

    private func perCoreUsage() -> [Double] {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO,
                                  &count, &info, &infoCount) == KERN_SUCCESS,
              let info else { return perCore }
        defer {
            vm_deallocate(mach_task_self_,
                          vm_address_t(UInt(bitPattern: info)),
                          vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.size))
        }
        let stride = Int(CPU_STATE_MAX)
        var ticks: [(u: UInt32, s: UInt32, i: UInt32, n: UInt32)] = []
        ticks.reserveCapacity(Int(count))
        for i in 0..<Int(count) {
            let base = i * stride
            ticks.append((UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]),
                          UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]),
                          UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]),
                          UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)])))
        }
        defer { lastCore = ticks }
        guard lastCore.count == ticks.count else { return Array(repeating: 0, count: ticks.count) }
        return zip(ticks, lastCore).map { cur, prev in
            let du = Double(cur.u &- prev.u)
            let ds = Double(cur.s &- prev.s)
            let di = Double(cur.i &- prev.i)
            let dn = Double(cur.n &- prev.n)
            let total = du + ds + di + dn
            return total > 0 ? min(max((du + ds + dn) / total, 0), 1) : 0
        }
    }

    private static func loadAverages() -> (Double, Double, Double)? {
        var values = [Double](repeating: 0, count: 3)
        guard getloadavg(&values, 3) == 3 else { return nil }
        return (values[0], values[1], values[2])
    }

    private func updateSlowStats() {
        let now = Date()
        guard now.timeIntervalSince(lastSlowAt) > 3 else { return }
        lastSlowAt = now
        battery = Self.readBattery()
        volumes = Self.readVolumes()
        if now.timeIntervalSince(lastBTAt) > 12 || bluetooth == nil {
            lastBTAt = now
            sampleBluetooth()
        }
        if !samplingProcesses { sampleProcesses() }
    }

    nonisolated private static func readBattery() -> BatteryInfo? {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else {
            return nil
        }
        for source in sources {
            guard let desc = IOPSGetPowerSourceDescription(snapshot, source)?
                .takeUnretainedValue() as? [String: Any] else { continue }
            let current = desc[kIOPSCurrentCapacityKey as String] as? Int ?? 0
            let maxCap = desc[kIOPSMaxCapacityKey as String] as? Int ?? 100
            guard maxCap > 0 else { continue }
            let charging = desc[kIOPSIsChargingKey as String] as? Bool ?? false
            let onAC = (desc[kIOPSPowerSourceStateKey as String] as? String) == kIOPSACPowerValue
            let toEmpty = desc[kIOPSTimeToEmptyKey as String] as? Int
            let toFull = desc[kIOPSTimeToFullChargeKey as String] as? Int
            // 系统在充电/计算中会给 -1 或 -2，当作「暂不可知」。
            let minutes = charging ? toFull : toEmpty
            return BatteryInfo(percent: Int(Double(current) / Double(maxCap) * 100),
                               charging: charging,
                               externalPower: onAC,
                               timeLeft: (minutes ?? -1) > 0 ? minutes : nil,
                               cycleCount: batteryCycleCount(),
                               celsius: batteryTemperature())
        }
        return nil
    }

    nonisolated private static func batteryCycleCount() -> Int? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard let prop = IORegistryEntryCreateCFProperty(service, "CycleCount" as CFString,
                                                         kCFAllocatorDefault, 0) else { return nil }
        return (prop.takeRetainedValue() as? NSNumber)?.intValue
    }

    nonisolated private static func batteryTemperature() -> Double? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard let prop = IORegistryEntryCreateCFProperty(service, "Temperature" as CFString,
                                                         kCFAllocatorDefault, 0),
              let raw = (prop.takeRetainedValue() as? NSNumber)?.doubleValue else { return nil }
        // AppleSmartBattery 的温度单位是 1/10 K；换算成摄氏度后落在合理范围才采用。
        let celsius = raw / 10.0 - 273.15
        return (celsius > 0 && celsius < 120) ? celsius : nil
    }

    /// 蓝牙：走 `system_profiler` 而不是 IOBluetooth。
    /// IOBluetooth 会触发 TCC 蓝牙权限（未声明用途字符串时进程会被直接 abort），
    /// 而 system_profiler 只读系统自身的配对信息，不需要额外授权，也不会弹框。
    private func sampleBluetooth() {
        if samplingBluetooth { return }
        samplingBluetooth = true
        Task.detached(priority: .utility) { [weak self] in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
            proc.arguments = ["SPBluetoothDataType", "-json"]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = FileHandle.nullDevice
            var info: BluetoothInfo?
            do {
                try proc.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                info = Self.parseBluetooth(data)
            } catch {
                info = nil
            }
            let parsed = info
            await MainActor.run {
                self?.bluetooth = parsed
                self?.samplingBluetooth = false
            }
        }
    }

    nonisolated private static func parseBluetooth(_ data: Data) -> BluetoothInfo? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = root["SPBluetoothDataType"] as? [[String: Any]],
              let first = list.first else { return nil }
        let controller = first["controller_properties"] as? [String: Any] ?? [:]
        let state = controller["controller_state"] as? String ?? ""
        let powered = state.contains("on")
        func names(_ key: String) -> [String] {
            guard let rows = first[key] as? [[String: Any]] else { return [] }
            return rows.flatMap { $0.keys }.sorted()
        }
        let connected = names("device_connected")
        let paired = connected + names("device_not_connected")
        return BluetoothInfo(powered: powered, devices: paired, connected: connected)
    }

    nonisolated private static func readVolumes() -> [VolumeInfo] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeTotalCapacityKey,
                                      .volumeAvailableCapacityForImportantUsageKey, .volumeIsBrowsableKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys,
                                                         options: [.skipHiddenVolumes]) ?? []
        var out: [VolumeInfo] = []
        for url in urls {
            let path = url.path
            // 系统合成卷不是用户理解的「磁盘」，列出来只会干扰。
            if path.hasPrefix("/System/Volumes/") { continue }
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  let total = values.volumeTotalCapacity, total > 0 else { continue }
            let free = values.volumeAvailableCapacityForImportantUsage ?? 0
            let used = max(Int64(total) - free, 0)
            out.append(VolumeInfo(mount: path,
                                  name: values.volumeName ?? url.lastPathComponent,
                                  used: UInt64(used),
                                  total: UInt64(total)))
        }
        return out.sorted { $0.mount == "/" && $1.mount != "/" }
    }

    private func sampleProcesses() {
        samplingProcesses = true
        Task.detached(priority: .utility) { [weak self] in
            let rows = ProcSampler.sample(limit: 5)
            let note = rows.isEmpty ? "读不到进程明细（系统限制）" : ""
            await MainActor.run {
                self?.topProcesses = rows
                self?.processesNote = note
                self?.samplingProcesses = false
            }
        }
    }

    private func bytes(_ v: UInt64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = [.useGB, .useMB]
        return f.string(fromByteCount: Int64(v))
    }

    private func rate(_ v: Double) -> String {
        if v < 1024 { return "0 KB/s" }
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = [.useKB, .useMB, .useGB]
        f.allowsNonnumericFormatting = false
        return f.string(fromByteCount: Int64(v)) + "/s"
    }
}

/// 进程占用排行：走 libproc 原生接口，不再 fork `/bin/ps`。
///
/// 走子进程有两个现实问题：部分受管/加固环境直接禁掉 `ps` 的执行（EPERM），
/// 另外 `ps` 的 `%cpu` 是「进程生命周期平均值」，看着和活动监视器对不上。
/// 这里用两次采样的 CPU 时间差除以墙钟间隔，得到的才是这一段的真实占用。
private enum ProcSampler {
    private static var lastTimes: [pid_t: UInt64] = [:]
    private static var lastStamp: CFAbsoluteTime = 0

    static func sample(limit: Int) -> [SystemMonitor.ProcInfo] {
        var pids = [pid_t](repeating: 0, count: 4096)
        let capacity = Int32(pids.count * MemoryLayout<pid_t>.stride)
        let got = pids.withUnsafeMutableBufferPointer { buf in
            proc_listpids(UInt32(PROC_ALL_PIDS), 0, buf.baseAddress, capacity)
        }
        guard got > 0 else { return [] }
        let count = Int(got) / MemoryLayout<pid_t>.stride

        let now = CFAbsoluteTimeGetCurrent()
        let elapsed = max(now - lastStamp, 0.2)
        var times: [pid_t: UInt64] = [:]
        var rows: [SystemMonitor.ProcInfo] = []

        for i in 0..<count {
            let pid = pids[i]
            guard pid > 0 else { continue }
            var info = rusage_info_v4()
            let rc = withUnsafeMutablePointer(to: &info) { ptr in
                ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rebound in
                    proc_pid_rusage(pid, RUSAGE_INFO_V4, rebound)
                }
            }
            guard rc == 0 else { continue }
            let cpuNS = info.ri_user_time + info.ri_system_time
            times[pid] = cpuNS
            let delta = lastTimes[pid].map { cpuNS > $0 ? cpuNS - $0 : 0 } ?? 0
            let cpu = Double(delta) / 1_000_000_000 / elapsed * 100
            rows.append(SystemMonitor.ProcInfo(pid: pid,
                                 name: name(of: pid),
                                 cpu: cpu,
                                 rss: info.ri_phys_footprint))
        }

        lastTimes = times
        lastStamp = now
        return rows
            .filter { $0.cpu > 0.05 }
            .sorted { $0.cpu > $1.cpu }
            .prefix(limit)
            .map { $0 }
    }

    private static func name(of pid: pid_t) -> String {
        var path = [CChar](repeating: 0, count: 4096)
        if proc_pidpath(pid, &path, UInt32(path.count)) > 0 {
            let full = String(cString: path)
            if let last = full.split(separator: "/").last { return String(last) }
        }
        var buf = [CChar](repeating: 0, count: 256)
        let len = proc_name(pid, &buf, UInt32(buf.count))
        return len > 0 ? String(cString: buf) : "pid \(pid)"
    }
}

/// GPU 利用率：不同机型暴露的键不完全一样，能拿到就显示，拿不到就返回 nil。
final class GPUSampler {
    func utilization() -> Double? {
        var best: Double?
        let match = IOServiceMatching("IOAccelerator")
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, match, &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }

        var entry = IOIteratorNext(iterator)
        while entry != 0 {
            defer {
                IOObjectRelease(entry)
                entry = IOIteratorNext(iterator)
            }
            guard let prop = IORegistryEntryCreateCFProperty(
                entry, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0
            ) else { continue }
            guard let dict = prop.takeRetainedValue() as? [String: Any] else { continue }

            // Apple Silicon / Intel 集显 / 独显的键名略有差异，按常见顺序取第一个有值的。
            for key in ["Device Utilization %", "GPU Activity(%)", "GPU Activity %", "Renderer Utilization %"] {
                if let v = dict[key] as? Int {
                    best = max(best ?? 0, Double(v))
                    break
                } else if let v = dict[key] as? Double {
                    best = max(best ?? 0, v)
                    break
                }
            }
        }
        // 部分驱动会把「渲染 + 光栅」相加或按队列计数，读数能飙到 150%、300%。
        // 利用率语义上最多 100%，超出就是口径问题，直接钳住，别在界面上显示 300%。
        if let v = best { return min(max(v, 0), 100) }
        return nil
    }

    /// 更细的 GPU 读数：利用率 + 渲染/光栅单元 + 显存占用（键名因机型而异，能拿几个算几个）。
    func detail() -> SystemMonitor.GPUDetail? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"),
                                           &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }

        var result: SystemMonitor.GPUDetail?
        var entry = IOIteratorNext(iterator)
        while entry != 0 {
            defer {
                IOObjectRelease(entry)
                entry = IOIteratorNext(iterator)
            }
            guard let prop = IORegistryEntryCreateCFProperty(
                entry, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0
            ), let dict = prop.takeRetainedValue() as? [String: Any] else { continue }

            func number(_ keys: [String]) -> Double? {
                for k in keys {
                    if let v = dict[k] as? Int { return Double(v) }
                    if let v = dict[k] as? Double { return v }
                }
                return nil
            }
            let util = number(["Device Utilization %", "GPU Activity(%)", "GPU Activity %", "Renderer Utilization %"]) ?? 0
            var used: UInt64?
            for k in ["In use system memory", "Alloc system memory", "vramUsedBytes"] {
                if let v = dict[k] as? Int, v > 0 { used = UInt64(v); break }
            }
            let detail = SystemMonitor.GPUDetail(utilization: min(max(util, 0), 100),
                                                 renderer: number(["Renderer Utilization %"]).map { min(max($0, 0), 100) },
                                                 tiler: number(["Tiler Utilization %"]).map { min(max($0, 0), 100) },
                                                 usedMemory: used)
            if detail.utilization >= (result?.utilization ?? -1) { result = detail }
        }
        return result
    }
}

// MARK: - 温度（AppleSMC）

/// 读 AppleSMC 的温度键。
///
/// SMC 的调用约定来自 osx-cpu-temp / smcFanControl 这类开源实现：
/// 先 `READ_KEYINFO` 拿数据类型与长度，再 `READ_BYTES` 拿字节；
/// `sp78` 是 8.8 定点数（高字节整数、低字节小数），所以值 = Int16(raw) / 256。
///
/// 不同机型键名差别很大（Intel 是 TC0P/TG0P，Apple Silicon 是 Tp0T/Tg0T…），
/// 所以这里不去猜，直接遍历 `#KEY` 把所有 `T` 开头的键读一遍，按前缀归类。
final class SMCSampler {
    private var conn: io_connect_t = 0
    private var opened = false
    private var keys: [(key: String, label: String)] = []

    private static let kernelIndexSMC: UInt32 = 2
    private static let cmdReadBytes: UInt8 = 5
    private static let cmdReadIndex: UInt8 = 8
    private static let cmdReadKeyInfo: UInt8 = 9

    init() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return }
        let kr = IOServiceOpen(service, mach_task_self_, 0, &conn)
        IOObjectRelease(service)
        guard kr == KERN_SUCCESS else { return }
        opened = true
        keys = discoverKeys()
    }

    deinit {
        if opened { IOServiceClose(conn) }
    }

    /// 读一组温度，按 CPU / GPU / 电池 / 机身 归类，每类只留最高的一条。
    func readTemperatures() -> [SystemMonitor.SensorTemp] {
        guard opened, !keys.isEmpty else { return [] }

        var best: [String: SystemMonitor.SensorTemp] = [:]
        for entry in keys {
            guard let value = readTemperature(entry.key), value > 1, value < 125 else { continue }
            if let existing = best[entry.label], existing.celsius >= value { continue }
            best[entry.label] = SystemMonitor.SensorTemp(id: entry.key,
                                                         label: entry.label,
                                                         key: entry.key,
                                                         celsius: value)
        }
        // 固定顺序，避免图表/卡片每秒跳位。
        let order = ["CPU", "GPU", "电池", "机身"]
        return order.compactMap { best[$0] }
    }

    /// 风扇转速：键名固定是 F0Ac / F1Ac …，类型 fpe2（14.2 定点，值 = 原始值 / 4）。
    /// 没有风扇的机型（MacBook Air / 部分 Apple Silicon）直接返回空数组。
    func readFans() -> [SystemMonitor.FanSpeed] {
        guard opened else { return [] }
        var out: [SystemMonitor.FanSpeed] = []
        for index in 0..<8 {
            let key = "F\(index)Ac"
            guard let info = keyInfo(key), info.size >= 2 else { continue }
            var input = SMCKeyData()
            var output = SMCKeyData()
            input.key = Self.fourCC(key)
            input.keyInfo.dataSize = UInt32(info.size)
            input.data8 = Self.cmdReadBytes
            guard call(&input, &output) else { continue }
            let b = Self.bytes(of: output)
            let rpm: Double
            if info.type == "fpe2" {
                rpm = Double(UInt16(b[0]) << 8 | UInt16(b[1])) / 4.0
            } else if info.type == "flt ", info.size >= 4 {
                let raw = UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3])
                rpm = Double(Float(bitPattern: raw))
            } else {
                continue
            }
            guard rpm.isFinite, rpm >= 0 else { continue }
            out.append(SystemMonitor.FanSpeed(id: key,
                                              label: index == 0 ? "风扇" : "风扇 \(index + 1)",
                                              rpm: rpm,
                                              key: key))
        }
        return out
    }

    // MARK: 私有

    /// 遍历 SMC 键表，只保留温度类（dataType == "sp78" / "flt "），并按前缀给中文名。
    private func discoverKeys() -> [(String, String)] {
        guard let count = readKeyCount() else { return [] }
        var out: [(String, String)] = []
        // 键表可能上千条，读类型只对 T 开头的做，避免启动卡顿。
        for i in 0..<count {
            guard let key = keyAt(index: i), key.hasPrefix("T") else { continue }
            guard let info = keyInfo(key), info.type == "sp78" || info.type == "flt " else { continue }
            if let label = Self.label(for: key) {
                out.append((key, label))
            }
        }
        return out
    }

    private static func label(for key: String) -> String? {
        // 只认几类常见前缀，其余（如 Ts0P 之类的杂项）丢掉，界面才不会花。
        if key.hasPrefix("TC") || key.hasPrefix("Tp") || key.hasPrefix("Te") || key.hasPrefix("Tf") {
            return "CPU"
        }
        if key.hasPrefix("TG") || key.hasPrefix("Tg") {
            return "GPU"
        }
        if key.hasPrefix("TB") {
            return "电池"
        }
        if key.hasPrefix("TH") || key.hasPrefix("TA") || key.hasPrefix("Tn") || key.hasPrefix("TN") {
            return "机身"
        }
        return nil
    }

    private func readKeyCount() -> Int? {
        var input = SMCKeyData()
        var output = SMCKeyData()
        input.key = Self.fourCC("#KEY")
        input.data8 = Self.cmdReadKeyInfo
        guard call(&input, &output) else { return nil }
        let size = Int(output.keyInfo.dataSize)
        guard size == 4 else { return nil }

        var readIn = SMCKeyData()
        var readOut = SMCKeyData()
        readIn.key = Self.fourCC("#KEY")
        readIn.keyInfo.dataSize = UInt32(size)
        readIn.data8 = Self.cmdReadBytes
        guard call(&readIn, &readOut) else { return nil }
        let b = Self.bytes(of: readOut)
        let n = Int(b[0]) << 24 | Int(b[1]) << 16 | Int(b[2]) << 8 | Int(b[3])
        return n > 0 ? n : nil
    }

    private func keyAt(index: Int) -> String? {
        var input = SMCKeyData()
        var output = SMCKeyData()
        input.data8 = Self.cmdReadIndex
        input.data32 = UInt32(index)
        guard call(&input, &output) else { return nil }
        let b = Self.bytes(of: output)
        let name = String(bytes: b.prefix(4), encoding: .ascii) ?? ""
        return name.count == 4 ? name : nil
    }

    private func keyInfo(_ key: String) -> (size: Int, type: String)? {
        var input = SMCKeyData()
        var output = SMCKeyData()
        input.key = Self.fourCC(key)
        input.data8 = Self.cmdReadKeyInfo
        guard call(&input, &output) else { return nil }
        let typeChars = withUnsafeBytes(of: output.keyInfo.dataType.bigEndian) { Array($0) }
        let type = String(bytes: typeChars, encoding: .ascii) ?? ""
        return (Int(output.keyInfo.dataSize), type)
    }

    private func readTemperature(_ key: String) -> Double? {
        guard let info = keyInfo(key), info.size >= 2 else { return nil }

        var input = SMCKeyData()
        var output = SMCKeyData()
        input.key = Self.fourCC(key)
        input.keyInfo.dataSize = UInt32(info.size)
        input.data8 = Self.cmdReadBytes
        guard call(&input, &output) else { return nil }

        let b = Self.bytes(of: output)
        if info.type == "sp78" {
            let raw = UInt16(b[0]) << 8 | UInt16(b[1])
            return Double(Int16(bitPattern: raw)) / 256.0
        }
        if info.type == "flt ", info.size >= 4 {
            let raw = UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3])
            let v = Double(Float(bitPattern: raw))
            return v.isFinite ? v : nil
        }
        return nil
    }

    private func call(_ input: inout SMCKeyData, _ output: inout SMCKeyData) -> Bool {
        var out = SMCKeyData()
        var outSize = MemoryLayout<SMCKeyData>.stride
        let kr = withUnsafePointer(to: &input) { ip in
            withUnsafeMutablePointer(to: &out) { op in
                IOConnectCallStructMethod(conn, Self.kernelIndexSMC, ip,
                                          MemoryLayout<SMCKeyData>.stride, op, &outSize)
            }
        }
        guard kr == KERN_SUCCESS else { return false }
        output = out
        return true
    }

    private static func fourCC(_ s: String) -> UInt32 {
        var r: UInt32 = 0
        for c in s.utf8 { r = (r << 8) + UInt32(c) }
        return r
    }

    private static func bytes(of data: SMCKeyData) -> [UInt8] {
        withUnsafeBytes(of: data.bytes) { Array($0) }
    }
}

// SMC 的用户态数据结构，字段顺序必须与内核 ABI 完全一致（共 80 字节）。
private struct SMCVers {
    var major: UInt8 = 0
    var minor: UInt8 = 0
    var build: UInt8 = 0
    var reserved: UInt8 = 0
    var release: UInt16 = 0
}

private struct SMCPLimitData {
    var version: UInt16 = 0
    var length: UInt16 = 0
    var cpuPLimit: UInt32 = 0
    var gpuPLimit: UInt32 = 0
    var memPLimit: UInt32 = 0
}

private struct SMCKeyInfo {
    var dataSize: UInt32 = 0
    var dataType: UInt32 = 0
    var dataAttributes: UInt8 = 0
    var reserved: (UInt8, UInt8, UInt8) = (0, 0, 0)
}

private struct SMCKeyData {
    var key: UInt32 = 0
    var vers = SMCVers()
    var pLimitData = SMCPLimitData()
    var keyInfo = SMCKeyInfo()
    var result: UInt8 = 0
    var status: UInt8 = 0
    var data8: UInt8 = 0
    var data32: UInt32 = 0
    var bytes: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) =
        (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
         0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
}

// MARK: - 页面

struct ResourceMonitorPage: View {
    @StateObject private var monitor = SystemMonitor.shared

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            SectionLabel("整机实时采样 · 每秒一次 · \(monitor.cores) 核 · 百分比统一为整机口径（100% = \(monitor.cores) 个核心全跑满）")

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)],
                      spacing: 12) {
                MetricCard(
                    title: "CPU",
                    icon: .cpu,
                    tint: loadTint(monitor.cpu),
                    percent: monitor.cpu,
                    primary: percentText(monitor.cpu),
                    detail: detailCPU,
                    ringText: false
                )
                MetricCard(
                    title: "GPU",
                    icon: .sparkles,
                    tint: monitor.gpu == nil ? .secondary : loadTint((monitor.gpu ?? 0) / 100),
                    percent: (monitor.gpu ?? 0) / 100,
                    primary: monitor.gpu.map { "\(Int(min(max($0, 0), 100)))%" } ?? "—",
                    detail: detailGPU,
                    ringText: false
                )
                MetricCard(
                    title: "内存",
                    icon: .grid,
                    tint: .accentColor,
                    percent: monitor.memoryTotal == 0 ? 0 : Double(monitor.memoryUsed) / Double(monitor.memoryTotal),
                    primary: monitor.memoryText,
                    detail: "可用 \(monitor.memoryFreeText) · 压缩与固连已计入"
                )
                MetricCard(
                    title: "磁盘",
                    icon: .folder,
                    tint: .accentColor,
                    percent: monitor.diskTotal == 0 ? 0 : Double(monitor.diskUsed) / Double(monitor.diskTotal),
                    primary: monitor.diskText,
                    detail: "读 \(monitor.readRateText) · 写 \(monitor.writeRateText)",
                    extra: AnyView(diskRateRow)
                )
                MetricCard(
                    title: "网络",
                    icon: .wifi,
                    tint: .accentColor,
                    percent: 0,
                    primary: "\(monitor.netInText) ↓",
                    detail: "↑ \(monitor.netOutText) · \(monitor.netInterface.isEmpty ? "无活动网卡" : monitor.netInterface)",
                    ringText: false,
                    ringHidden: true,
                    extra: AnyView(netRateRow)
                )
                MetricCard(
                    title: "电池",
                    icon: .device,
                    tint: batteryTint,
                    percent: Double(monitor.battery?.percent ?? 0) / 100,
                    primary: monitor.battery.map { "\($0.percent)%" } ?? "无电池",
                    detail: batteryDetail,
                    ringHidden: monitor.battery == nil,
                    splitRing: true
                )
            }

            // 蓝牙是状态条，跟网络/电池同级放在首屏，不必滚到底部才能看到。
            bluetoothCard

            HStack(alignment: .top, spacing: 12) {
                coreCard
                sensorCard
            }

            HStack(alignment: .top, spacing: 12) {
                volumeCard
                processCard
            }


            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("近 90 秒").font(.system(size: 11, weight: .medium))
                    Spacer()
                    legend(color: .accentColor, text: "CPU")
                    legend(color: .secondary, text: "内存")
                    legend(color: .primary.opacity(0.45), text: "磁盘读写")
                }
                Sparkline(samples: monitor.history)
                    .frame(height: 148)
                Rectangle().fill(Palette.hairline).frame(height: 1)
                Text("采样来源：host_processor_info · host_statistics · getifaddrs · IOBlockStorageDriver · IOAccelerator · IOPowerSources · IOBluetooth · AppleSMC。")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .card(padding: 14)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .onAppear { monitor.start() }
        .onDisappear { monitor.stop() }
    }

    // MARK: 文案

    private var detailCPU: String {
        var parts = ["用户 \(percentText(monitor.userCPU))", "系统 \(percentText(monitor.sysCPU))"]
        if let la = monitor.loadAverage {
            parts.append(String(format: "负载 %.2f", la.one))
        }
        // 说明口径：负载是「可运行队列长度」，1.0 ≈ 一个核满负荷，与百分比不同量纲。
        return parts.joined(separator: " · ")
    }

    private var detailGPU: String {
        guard let d = monitor.gpuDetail else {
            return monitor.gpu == nil ? "该机型未提供利用率统计" : "来自 IOAccelerator"
        }
        var parts: [String] = []
        if let r = d.renderer { parts.append("渲染 \(Int(r))%") }
        if let t = d.tiler { parts.append("光栅 \(Int(t))%") }
        if let used = d.usedMemory { parts.append("显存 \(byteText(used))") }
        return parts.isEmpty ? "来自 IOAccelerator" : parts.joined(separator: " · ")
    }

    private var batteryDetail: String {
        guard let b = monitor.battery else { return "台式机没有内置电池，接电源供电" }
        var parts: [String] = []
        parts.append(b.charging ? "正在充电" : (b.externalPower ? "已接通电源" : "电池供电"))
        if let left = b.timeLeft, left > 0 {
            parts.append(b.charging ? "约 \(left) 分钟充满" : "约 \(left / 60) 小时 \(left % 60) 分")
        }
        if let c = b.cycleCount { parts.append("\(c) 次循环") }
        if let t = b.celsius { parts.append("\(Int(t.rounded()))°") }
        return parts.joined(separator: " · ")
    }

    private var batteryTint: Color {
        guard let b = monitor.battery else { return .secondary }
        if b.charging { return Palette.online }
        return b.percent <= 15 ? Palette.danger : (b.percent <= 30 ? Palette.warn : .accentColor)
    }

    private func loadTint(_ v: Double) -> Color {
        v >= 0.85 ? Palette.danger : (v >= 0.6 ? Palette.warn : .accentColor)
    }

    // MARK: 每核

    private var coreCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Text("每核占用").font(.system(size: 11.5, weight: .medium))
                Spacer()
                if let la = monitor.loadAverage {
                    Text(String(format: "负载 %.2f / %.2f / %.2f", la.one, la.five, la.fifteen))
                        .font(.system(size: 9.5, design: .rounded))
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                }
            }

            let cores = Array(monitor.perCore.enumerated())
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 4), spacing: 5) {
                ForEach(cores, id: \.offset) { idx, v in
                    VStack(spacing: 2) {
                        GeometryReader { geo in
                            ZStack(alignment: .bottom) {
                                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                    .fill(Color.primary.opacity(0.07))
                                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                    .fill(loadTint(v))
                                    .frame(height: max(2, geo.size.height * v))
                            }
                        }
                        .frame(height: 22)
                        Text("\(idx)")
                            .font(.system(size: 8, design: .rounded))
                            .foregroundStyle(.tertiary)
                            .monospacedDigit()
                    }
                    .help("核心 \(idx)：\(percentText(v))")
                }
            }
            if monitor.perCore.isEmpty {
                Text("该机型不提供逐核统计").font(.system(size: 10)).foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: 168, alignment: .topLeading)
        .card(padding: 13)
    }

    // MARK: 传感器

    private var sensorCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Text("温度与散热").font(.system(size: 11.5, weight: .medium))
                Spacer()
                Text(thermalText)
                    .font(.system(size: 9.5))
                    .foregroundStyle(thermalColor)
                if let limit = monitor.speedLimit {
                    Text("限速 \(limit)%")
                        .font(.system(size: 9.5, design: .rounded))
                        .foregroundStyle(limit >= 100 ? Palette.online : Palette.warn)
                        .monospacedDigit()
                }
            }

            if monitor.sensors.isEmpty {
                Text("普通权限读不到 SMC 温度键（需要 root），这里用系统热压力与限速反映散热状态。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(monitor.sensors) { s in
                            tempPill(s)
                        }
                    }
                }
                .frame(height: 22)
            }

            if !fanRows.isEmpty {
                // 多风扇机型（如 6 风扇）一行放不下，按 3 个一组换行，避免标签被压成竖排。
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(fanRows.enumerated()), id: \.offset) { _, row in
                        HStack(spacing: 6) {
                            ForEach(row) { f in
                                fanPill(f)
                            }
                            Spacer(minLength: 0)
                        }
                    }
                    if activeFans.count < monitor.fans.count {
                        Text("另有 \(monitor.fans.count - activeFans.count) 颗风扇静止")
                            .font(.system(size: 9))
                            .foregroundStyle(.tertiary)
                    }
                }
            } else if !monitor.fans.isEmpty {
                Text("\(monitor.fans.count) 颗风扇全部静止，机身负载不高")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)
            } else {
                Text("没有可读的风扇转速（SMC 需更高权限）")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: 168, alignment: .topLeading)
        .card(padding: 13)
    }

    /// 单个风扇：多风扇时带上 F1/F2 短标号，否则只看转速分不清是哪一颗。
    private func fanPill(_ f: SystemMonitor.FanSpeed) -> some View {
        // 键名 F0Ac…F7Ac 里的数字就是风扇序号，+1 后得到 F1…F8。
        let index = f.key.dropFirst().prefix(1).first.flatMap { Int(String($0)) }
        let short = index.map { "F\($0 + 1)" } ?? "F"
        return HStack(spacing: 4) {
            Image(systemName: "fanblades")
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
            if activeFans.count > 1 {
                Text(verbatim: short)
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
            }
            Text(verbatim: "\(Int(f.rpm.rounded())) rpm")
                .font(.system(size: 10.5, weight: .medium, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
        }
        .fixedSize()
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(Capsule().fill(Color.primary.opacity(0.05)))
        .help("\(f.label) · \(f.key)")
    }

    private func tempPill(_ s: SystemMonitor.SensorTemp) -> some View {
        let tint: Color = s.celsius >= 85 ? Palette.danger
            : (s.celsius >= 70 ? Palette.warn : Palette.online)
        return HStack(spacing: 4) {
            Text(s.label).font(.system(size: 9.5)).foregroundStyle(.secondary).lineLimit(1)
            Text("\(Int(s.celsius.rounded()))°")
                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                .foregroundStyle(tint)
                .monospacedDigit()
                .lineLimit(1)
        }
        .fixedSize()
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Capsule().fill(tint.opacity(0.12)))
        .help("\(s.label) 传感器 \(s.key)")
    }

    // MARK: 蓝牙

    /// 一行的外设条：蓝牙开关状态 + 当前连接/已配对的设备名。
    /// 数据来自 system_profiler（不走 IOBluetooth，避免 TCC 弹框或直接 abort）。
    private var bluetoothCard: some View {
        HStack(spacing: 8) {
            Image(systemName: "wave.3.right.circle")
                .font(.system(size: 12))
                .foregroundStyle(monitor.bluetooth?.powered == true ? Palette.accent : Color.secondary)

            Text("蓝牙")
                .font(.system(size: 11, weight: .medium))

            if let bt = monitor.bluetooth {
                Text(bt.powered ? "已开启" : "已关闭")
                    .font(.system(size: 10.5))
                    .foregroundStyle(bt.powered ? Palette.online : Color.secondary)
                if !bt.connected.isEmpty {
                    Text("· 已连接 \(bt.connected.joined(separator: "、"))")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text("· 没有设备连接")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 4)
                Text("已配对 \(bt.devices.count) 台")
                    .font(.system(size: 9.5, design: .rounded))
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
            } else {
                Text("读不到蓝牙信息（系统未提供）")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                Spacer(minLength: 0)
            }
        }
        .padding(.vertical, 9)
        .padding(.horizontal, 13)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(.ultraThinMaterial))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(Palette.cardStroke, lineWidth: 1))
    }

    // MARK: 磁盘卷

    private var volumeCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("磁盘卷").font(.system(size: 11.5, weight: .medium))
                Spacer()
                Text("\(monitor.volumes.count) 个").font(.system(size: 9.5)).foregroundStyle(.tertiary)
            }
            if monitor.volumes.isEmpty {
                Text("没有可列出的卷").font(.system(size: 10.5)).foregroundStyle(.tertiary)
            } else {
                ForEach(monitor.volumes.prefix(4)) { v in
                    volumeRow(v)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: 168, alignment: .topLeading)
        .card(padding: 13)
    }

    private func volumeRow(_ v: SystemMonitor.VolumeInfo) -> some View {
        let ratio = min(max(Double(v.used) / Double(max(v.total, 1)), 0), 1)
        let barTint: Color = ratio > 0.9 ? Palette.warn : Palette.accent
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(v.name)
                    .font(.system(size: 10.5, weight: .medium))
                    .lineLimit(1)
                Spacer()
                Text(byteText(v.used) + " / " + byteText(v.total))
                    .font(.system(size: 9.5, design: .rounded))
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.07))
                    Capsule().fill(barTint)
                        .frame(width: geo.size.width * CGFloat(ratio))
                }
            }
            .frame(height: 4)
        }
        .padding(.vertical, 2)
    }

    // MARK: 进程

    private var processCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Text("占用最高").font(.system(size: 11.5, weight: .medium))
                Text("整机占比").font(.system(size: 9)).foregroundStyle(.tertiary)
                Spacer()
                Text("CPU").font(.system(size: 9)).foregroundStyle(.tertiary)
            }
            if monitor.topProcesses.isEmpty {
                Text(monitor.processesNote.isEmpty ? "正在读取进程列表…" : monitor.processesNote)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            } else {
                ForEach(monitor.topProcesses) { p in
                    let share = machineShare(p)
                    HStack(spacing: 6) {
                        Text(p.name)
                            .font(.system(size: 10.5))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(byteText(p.rss))
                            .font(.system(size: 9, design: .rounded))
                            .foregroundStyle(.tertiary)
                            .monospacedDigit()
                        Text(String(format: "%.1f%%", share))
                            .font(.system(size: 10, weight: .medium, design: .rounded))
                            .foregroundStyle(share > 40 ? Palette.warn : Color.secondary)
                            .monospacedDigit()
                            .frame(width: 46, alignment: .trailing)
                            .help(String(format: "单核口径 %.0f%%（最多 100%% = 占满全部 %d 核）",
                                         p.cpu, monitor.cores))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: 168, alignment: .topLeading)
        .card(padding: 13)
    }

    // MARK: 小工具

    private var diskRateRow: some View {
        HStack(spacing: 8) {
            ratePill(icon: .downArrow, text: monitor.readRateText)
            ratePill(icon: .upArrow, text: monitor.writeRateText)
            Spacer(minLength: 0)
        }
    }

    private var netRateRow: some View {
        HStack(spacing: 8) {
            ratePill(icon: .downArrow, text: monitor.netInText)
            ratePill(icon: .upArrow, text: monitor.netOutText)
            Spacer(minLength: 0)
        }
    }

    private func ratePill(icon: Icon, text: String) -> some View {
        HStack(spacing: 3) {
            icon.body(size: 8).foregroundStyle(.secondary)
            Text(text)
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Capsule().fill(Color.primary.opacity(0.06)))
    }

    /// 转起来的风扇才占位置；静止的那些在标题行下面用一句话交代，不必排一排 0 rpm。
    private var activeFans: [SystemMonitor.FanSpeed] {
        monitor.fans.filter { $0.rpm >= 0.5 }
    }

    /// 风扇按每行 3 个分组，多风扇机型也能完整显示。
    private var fanRows: [[SystemMonitor.FanSpeed]] {
        let items = activeFans
        return stride(from: 0, to: items.count, by: 3).map { start in
            Array(items[start..<min(start + 3, items.count)])
        }
    }

    private var thermalText: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "热压力正常"
        case .fair: return "热压力偏高"
        case .serious: return "热压力很高"
        case .critical: return "热压力临界"
        @unknown default: return "热压力未知"
        }
    }

    private var thermalColor: Color {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return Palette.online
        case .fair: return Palette.warn
        default: return Palette.danger
        }
    }

    private func percentText(_ v: Double) -> String {
        // 统一口径：0…100%。上游偶发越界（驱动读数、tick 回绕）也不能显示成 137%。
        "\(Int((min(max(v, 0), 1) * 100).rounded()))%"
    }

    /// 进程 CPU 的「整机占比」。
    ///
    /// libproc 给的是「单核口径」：一个把 8 个核跑满的进程能到 800%，
    /// 看着像 bug（也确实被当成 bug 反馈过）。除以核心数就是整机占比，
    /// 语义与 CPU 卡片上的百分比一致，也永远不超过 100%。
    private func machineShare(_ p: SystemMonitor.ProcInfo) -> Double {
        let cores = Double(max(monitor.cores, 1))
        return min(max(p.cpu / cores, 0), 100)
    }

    private func byteText(_ v: UInt64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = [.useKB, .useMB, .useGB]
        f.allowsNonnumericFormatting = false
        return f.string(fromByteCount: Int64(v))
    }

    private func legend(color: Color, text: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text).font(.system(size: 10)).foregroundStyle(.secondary)
        }
    }
}

private struct MetricCard: View {
    let title: String
    let icon: Icon
    let tint: Color
    let percent: Double
    let primary: String
    let detail: String
    /// 环里是否再写一遍百分比；CPU / GPU 的主数值已是百分比，重复显示反而吵。
    var ringText: Bool = true
    /// 不画环（网络这种没有「总量」概念的指标）。
    var ringHidden: Bool = false
    /// 环被拆成左右两段（电池：剩余与已用）。
    var splitRing: Bool = false
    /// 详情行下方再挂一行自定义内容（磁盘的读写速率）。
    var extra: AnyView? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            if !ringHidden {
                Ring(progress: min(max(percent, 0), 1), tint: tint, showText: ringText, split: splitRing)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    icon.body(size: 11).foregroundStyle(tint)
                    Text(title).font(.system(size: 11.5, weight: .medium))
                }
                Text(primary)
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(detail)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let extra { extra.padding(.top, 1) }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        // 固定高度：四张卡无论文案多长都一样大，网格不会因为详情行数变化而跳动。
        .frame(height: 118, alignment: .topLeading)
        .card(padding: 14)
    }
}

private struct Ring: View {
    let progress: Double
    let tint: Color
    var showText: Bool = true
    /// 电池用：内圈细一档，避免和前景环抢视线。
    var split: Bool = false

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.primary.opacity(split ? 0.05 : 0.08), lineWidth: split ? 5 : 7)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(tint.gradient, style: StrokeStyle(lineWidth: split ? 5 : 7, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.5), value: progress)
            if showText {
                Text("\(Int((progress * 100).rounded()))%")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .monospacedDigit()
            } else {
                Circle().fill(tint.opacity(0.16)).frame(width: 14, height: 14)
            }
        }
        .frame(width: 62, height: 62)
    }
}

/// 多线迷你曲线（CPU 蓝 / 内存紫 / 磁盘读写橙），带纵轴百分比与横轴秒数刻度。
private struct Sparkline: View {
    let samples: [SystemMonitor.Sample]

    private let axisWidth: CGFloat = 26
    private let axisHeight: CGFloat = 14

    var body: some View {
        GeometryReader { geo in
            let plotW = max(geo.size.width - axisWidth, 10)
            let plotH = max(geo.size.height - axisHeight, 10)
            let count = max(samples.count - 1, 1)

            ZStack(alignment: .topLeading) {
                // 横向网格 + 纵轴百分比
                ForEach(0..<5) { i in
                    let ratio = CGFloat(i) / 4
                    let y = plotH * ratio
                    Path { p in
                        p.move(to: CGPoint(x: axisWidth, y: y))
                        p.addLine(to: CGPoint(x: axisWidth + plotW, y: y))
                    }
                    .stroke(Color.primary.opacity(i == 4 ? 0.14 : 0.06), lineWidth: 1)

                    Text("\(100 - i * 25)%")
                        .font(.system(size: 8, design: .rounded))
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                        .frame(width: axisWidth - 4, alignment: .trailing)
                        .offset(y: y - 5)
                }

                // 纵向网格（每 15 秒一条）+ 横轴秒数
                ForEach(0..<7) { i in
                    let ratio = CGFloat(i) / 6
                    let x = axisWidth + plotW * ratio
                    Path { p in
                        p.move(to: CGPoint(x: x, y: 0))
                        p.addLine(to: CGPoint(x: x, y: plotH))
                    }
                    .stroke(Color.primary.opacity(0.04), lineWidth: 1)

                    Text("-\(90 - i * 15)s")
                        .font(.system(size: 8, design: .rounded))
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                        .offset(x: x - 11, y: plotH + 1)
                }

                line(color: Palette.accent, key: \.cpu, width: plotW, height: plotH, count: count)
                    .offset(x: axisWidth)
                line(color: Color.secondary, key: \.memory, width: plotW, height: plotH, count: count)
                    .offset(x: axisWidth)
                diskLine(width: plotW, height: plotH, count: count)
                    .offset(x: axisWidth)
            }
        }
    }

    private func line(color: Color, key: KeyPath<SystemMonitor.Sample, Double>,
                      width: CGFloat, height: CGFloat, count: Int) -> some View {
        Path { p in
            for (i, s) in samples.enumerated() {
                let x = width * CGFloat(i) / CGFloat(count)
                let y = height * (1 - CGFloat(min(max(s[keyPath: key], 0), 1)))
                if i == 0 { p.move(to: CGPoint(x: x, y: y)) } else { p.addLine(to: CGPoint(x: x, y: y)) }
            }
        }
        .stroke(color.opacity(0.85), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
    }

    /// 磁盘读写速率没有「百分比」，按窗口内峰值归一化，画成面积图更好认。
    private func diskLine(width: CGFloat, height: CGFloat, count: Int) -> some View {
        let peak = max(samples.map { max($0.readRate, $0.writeRate) }.max() ?? 0, 1)
        return ZStack {
            area(key: \.readRate, peak: peak, width: width, height: height, count: count, color: Palette.accent.opacity(0.7))
            area(key: \.writeRate, peak: peak, width: width, height: height, count: count, color: Color.primary.opacity(0.22))
        }
    }

    private func area(key: KeyPath<SystemMonitor.Sample, Double>, peak: Double,
                      width: CGFloat, height: CGFloat, count: Int, color: Color) -> some View {
        Path { p in
            p.move(to: CGPoint(x: 0, y: height))
            for (i, s) in samples.enumerated() {
                let x = width * CGFloat(i) / CGFloat(count)
                let v = min(max(s[keyPath: key] / peak, 0), 1)
                p.addLine(to: CGPoint(x: x, y: height * (1 - CGFloat(v))))
            }
            p.addLine(to: CGPoint(x: width, y: height))
            p.closeSubpath()
        }
        .fill(color.opacity(0.16))
    }
}

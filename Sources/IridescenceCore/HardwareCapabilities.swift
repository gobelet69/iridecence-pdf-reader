import Darwin
import Foundation
import IOKit.ps
import Metal
import Synchronization

public struct ARM64FeatureSet: Sendable, Equatable {
    public let neon: Bool
    public let fp16: Bool
    public let dotprod: Bool
    public let lse: Bool
    public let bf16: Bool
    public let i8mm: Bool
    public let sme: Bool

    public init(neon: Bool, fp16: Bool, dotprod: Bool, lse: Bool, bf16: Bool, i8mm: Bool, sme: Bool) {
        self.neon = neon
        self.fp16 = fp16
        self.dotprod = dotprod
        self.lse = lse
        self.bf16 = bf16
        self.i8mm = i8mm
        self.sme = sme
    }
}

public enum MemoryPressureLevel: Int, Sendable, Equatable, Comparable {
    case normal = 0
    case warning = 1
    case critical = 2

    public static func < (lhs: MemoryPressureLevel, rhs: MemoryPressureLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public enum PowerSource: String, Sendable, Equatable {
    case ac
    case battery
    case unknown
}

public struct StaticHardwareProfile: Sendable, Equatable {
    public let physicalMemoryBytes: UInt64
    public let physicalMemoryGB: Int
    public let totalCores: Int
    public let performanceCores: Int
    public let efficiencyCores: Int
    public let cacheLineBytes: Int
    public let vmPageBytes: Int
    public let l1DataCacheBytes: Int
    public let l2CacheBytes: Int
    public let cpuBrand: String
    public let armFeatures: ARM64FeatureSet
    public let gpuName: String?
    public let gpuHasUnifiedMemory: Bool
    public let gpuRecommendedMaxWorkingSetBytes: UInt64
    public let osVersionString: String

    public init(
        physicalMemoryBytes: UInt64,
        physicalMemoryGB: Int,
        totalCores: Int,
        performanceCores: Int,
        efficiencyCores: Int,
        cacheLineBytes: Int,
        vmPageBytes: Int,
        l1DataCacheBytes: Int,
        l2CacheBytes: Int,
        cpuBrand: String,
        armFeatures: ARM64FeatureSet,
        gpuName: String?,
        gpuHasUnifiedMemory: Bool,
        gpuRecommendedMaxWorkingSetBytes: UInt64,
        osVersionString: String
    ) {
        self.physicalMemoryBytes = physicalMemoryBytes
        self.physicalMemoryGB = physicalMemoryGB
        self.totalCores = totalCores
        self.performanceCores = performanceCores
        self.efficiencyCores = efficiencyCores
        self.cacheLineBytes = cacheLineBytes
        self.vmPageBytes = vmPageBytes
        self.l1DataCacheBytes = l1DataCacheBytes
        self.l2CacheBytes = l2CacheBytes
        self.cpuBrand = cpuBrand
        self.armFeatures = armFeatures
        self.gpuName = gpuName
        self.gpuHasUnifiedMemory = gpuHasUnifiedMemory
        self.gpuRecommendedMaxWorkingSetBytes = gpuRecommendedMaxWorkingSetBytes
        self.osVersionString = osVersionString
    }
}

public struct DynamicSystemConditions: Sendable, Equatable {
    public let thermalState: ProcessInfo.ThermalState
    public let memoryPressure: MemoryPressureLevel
    public let isLowPowerMode: Bool
    public let powerSource: PowerSource

    public init(
        thermalState: ProcessInfo.ThermalState,
        memoryPressure: MemoryPressureLevel,
        isLowPowerMode: Bool,
        powerSource: PowerSource
    ) {
        self.thermalState = thermalState
        self.memoryPressure = memoryPressure
        self.isLowPowerMode = isLowPowerMode
        self.powerSource = powerSource
    }
}

/// Caches static Apple Silicon hardware/system capabilities once and tracks dynamic
/// thermal, memory-pressure, and power conditions strictly via event-driven observers.
public final class HardwareCapabilities: @unchecked Sendable {
    public static let shared = HardwareCapabilities()

    public let staticProfile: StaticHardwareProfile

    private struct State: @unchecked Sendable {
        var conditions: DynamicSystemConditions
        var observers: [UUID: @Sendable (DynamicSystemConditions) -> Void] = [:]
    }

    private let state: Mutex<State>
    private var memoryPressureSource: DispatchSourceMemoryPressure?
    private var notificationTokens: [NSObjectProtocol] = []

    public init() {
        let profile = Self.probeStaticProfile()
        self.staticProfile = profile

        let proc = ProcessInfo.processInfo
        let initial = DynamicSystemConditions(
            thermalState: proc.thermalState,
            memoryPressure: .normal,
            isLowPowerMode: proc.isLowPowerModeEnabled,
            powerSource: Self.probePowerSource()
        )
        self.state = Mutex(State(conditions: initial))
        setupObservers()
    }

    deinit {
        memoryPressureSource?.cancel()
        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
    }

    public var dynamicConditions: DynamicSystemConditions {
        state.withLock { $0.conditions }
    }

    @discardableResult
    public func addObserver(_ handler: @escaping @Sendable (DynamicSystemConditions) -> Void) -> UUID {
        let id = UUID()
        state.withLock { $0.observers[id] = handler }
        return id
    }

    public func removeObserver(_ id: UUID) {
        _ = state.withLock { $0.observers.removeValue(forKey: id) }
    }

    private func setupObservers() {
        let queue = DispatchQueue(label: "com.111iridescence.pdfreader.hwcaps", qos: .utility)

        let mpSource = DispatchSource.makeMemoryPressureSource(
            eventMask: [.normal, .warning, .critical],
            queue: queue
        )
        mpSource.setEventHandler { [weak self, weak mpSource] in
            guard let self, let mpSource else { return }
            let mask = mpSource.data
            let level: MemoryPressureLevel
            if mask.contains(.critical) {
                level = .critical
            } else if mask.contains(.warning) {
                level = .warning
            } else {
                level = .normal
            }
            self.updateConditions { cond in
                DynamicSystemConditions(
                    thermalState: cond.thermalState,
                    memoryPressure: level,
                    isLowPowerMode: cond.isLowPowerMode,
                    powerSource: cond.powerSource
                )
            }
        }
        mpSource.resume()
        self.memoryPressureSource = mpSource

        let nc = NotificationCenter.default
        let thermalToken = nc.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            let t = ProcessInfo.processInfo.thermalState
            let pwr = Self.probePowerSource()
            self.updateConditions { cond in
                DynamicSystemConditions(
                    thermalState: t,
                    memoryPressure: cond.memoryPressure,
                    isLowPowerMode: cond.isLowPowerMode,
                    powerSource: pwr
                )
            }
        }
        notificationTokens.append(thermalToken)

        let lpmToken = nc.addObserver(
            forName: Notification.Name.NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            let lpm = ProcessInfo.processInfo.isLowPowerModeEnabled
            let pwr = Self.probePowerSource()
            self.updateConditions { cond in
                DynamicSystemConditions(
                    thermalState: cond.thermalState,
                    memoryPressure: cond.memoryPressure,
                    isLowPowerMode: lpm,
                    powerSource: pwr
                )
            }
        }
        notificationTokens.append(lpmToken)
    }

    private func updateConditions(_ transform: (DynamicSystemConditions) -> DynamicSystemConditions) {
        let (updated, callbacks): (DynamicSystemConditions?, [@Sendable (DynamicSystemConditions) -> Void]) = state.withLock { st in
            let next = transform(st.conditions)
            guard next != st.conditions else { return (nil, []) }
            st.conditions = next
            return (next, Array(st.observers.values))
        }
        guard let updated else { return }
        for cb in callbacks {
            cb(updated)
        }
    }

    // MARK: - Static System Probes (Called Once)

    private static func sysctlInt(_ name: String) -> Int? {
        var val: Int64 = 0
        var size = MemoryLayout<Int64>.size
        if sysctlbyname(name, &val, &size, nil, 0) == 0 {
            return Int(val)
        }
        var val32: Int32 = 0
        var size32 = MemoryLayout<Int32>.size
        if sysctlbyname(name, &val32, &size32, nil, 0) == 0 {
            return Int(val32)
        }
        return nil
    }

    private static func sysctlBool(_ name: String) -> Bool {
        (sysctlInt(name) ?? 0) != 0
    }

    private static func sysctlString(_ name: String) -> String? {
        var size: Int = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        let bytes = buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    public static func probePowerSource() -> PowerSource {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let rawType = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else {
            return .unknown
        }
        if rawType == kIOPSACPowerValue {
            return .ac
        } else if rawType == kIOPSBatteryPowerValue {
            return .battery
        }
        return .unknown
    }

    private static func probeStaticProfile() -> StaticHardwareProfile {
        let proc = ProcessInfo.processInfo
        let memBytes = proc.physicalMemory
        let memGB = max(1, Int((Double(memBytes) / 1_073_741_824.0).rounded()))
        let totalCores = max(1, sysctlInt("hw.logicalcpu") ?? proc.processorCount)
        let perfCores = max(1, sysctlInt("hw.perflevel0.physicalcpu") ?? max(1, totalCores / 2))
        let effCores = max(0, sysctlInt("hw.perflevel1.physicalcpu") ?? max(0, totalCores - perfCores))
        let cacheLine = max(64, sysctlInt("hw.cachelinesize") ?? 128)
        let vmPage = max(4096, sysctlInt("hw.pagesize") ?? 16384)
        let l1d = sysctlInt("hw.l1dcachesize") ?? 65536
        let l2 = sysctlInt("hw.l2cachesize") ?? 4_194_304
        let brand = sysctlString("machdep.cpu.brand_string") ?? "Apple Silicon"

        let features = ARM64FeatureSet(
            neon: sysctlBool("hw.optional.neon") || sysctlBool("hw.optional.arm.AdvSIMD"),
            fp16: sysctlBool("hw.optional.arm.FEAT_FP16") || sysctlBool("hw.optional.neon_fp16"),
            dotprod: sysctlBool("hw.optional.arm.FEAT_DotProd"),
            lse: sysctlBool("hw.optional.arm.FEAT_LSE") || sysctlBool("hw.optional.armv8_1_atomics"),
            bf16: sysctlBool("hw.optional.arm.FEAT_BF16"),
            i8mm: sysctlBool("hw.optional.arm.FEAT_I8MM"),
            sme: sysctlBool("hw.optional.arm.FEAT_SME")
        )

        var gpuName: String? = nil
        var unified = true
        var recMem: UInt64 = 0
        if let dev = MTLCreateSystemDefaultDevice() {
            gpuName = dev.name
            unified = dev.hasUnifiedMemory
            recMem = dev.recommendedMaxWorkingSetSize
        }

        let v = proc.operatingSystemVersion
        let osStr = "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"

        return StaticHardwareProfile(
            physicalMemoryBytes: memBytes,
            physicalMemoryGB: memGB,
            totalCores: totalCores,
            performanceCores: perfCores,
            efficiencyCores: effCores,
            cacheLineBytes: cacheLine,
            vmPageBytes: vmPage,
            l1DataCacheBytes: l1d,
            l2CacheBytes: l2,
            cpuBrand: brand,
            armFeatures: features,
            gpuName: gpuName,
            gpuHasUnifiedMemory: unified,
            gpuRecommendedMaxWorkingSetBytes: recMem,
            osVersionString: osStr
        )
    }
}

import Foundation

public struct ResourceBudgets: Sendable, Equatable {
    public let maxResidentCleanDocuments: Int
    public let thumbnailCacheByteLimit: Int
    public let thumbnailCacheCountLimit: Int
    public let thumbnailPrefetchRadius: Int
    public let ocrMaxConcurrency: Int
    public let keepOCRScratchBuffer: Bool
    public let indexingBatchPauseMs: Int
    public let helperMinItemCount: Int
    public let helperMinTotalBytes: UInt64

    public init(
        maxResidentCleanDocuments: Int,
        thumbnailCacheByteLimit: Int,
        thumbnailCacheCountLimit: Int,
        thumbnailPrefetchRadius: Int,
        ocrMaxConcurrency: Int,
        keepOCRScratchBuffer: Bool,
        indexingBatchPauseMs: Int,
        helperMinItemCount: Int,
        helperMinTotalBytes: UInt64
    ) {
        self.maxResidentCleanDocuments = maxResidentCleanDocuments
        self.thumbnailCacheByteLimit = thumbnailCacheByteLimit
        self.thumbnailCacheCountLimit = thumbnailCacheCountLimit
        self.thumbnailPrefetchRadius = thumbnailPrefetchRadius
        self.ocrMaxConcurrency = ocrMaxConcurrency
        self.keepOCRScratchBuffer = keepOCRScratchBuffer
        self.indexingBatchPauseMs = indexingBatchPauseMs
        self.helperMinItemCount = helperMinItemCount
        self.helperMinTotalBytes = helperMinTotalBytes
    }
}

/// Computes adaptive memory, concurrency, caching, and thermal budgets dynamically from
/// `StaticHardwareProfile` and live `DynamicSystemConditions` across all Apple Silicon Macs (8 GB–128+ GB).
public final class AdaptiveResourcePolicy: @unchecked Sendable {
    public static let shared = AdaptiveResourcePolicy()

    private let capabilities: HardwareCapabilities

    public init(capabilities: HardwareCapabilities = .shared) {
        self.capabilities = capabilities
    }

    public var currentBudgets: ResourceBudgets {
        Self.compute(staticProfile: capabilities.staticProfile, dynamic: capabilities.dynamicConditions)
    }

    public func shouldUseExternalIndexer(itemCount: Int, totalBytes: UInt64) -> Bool {
        let budgets = currentBudgets
        return itemCount >= budgets.helperMinItemCount && totalBytes >= budgets.helperMinTotalBytes
    }

    public func recommendedIndexingWorkers(itemCount: Int, totalBytes: UInt64, isExternalHelper: Bool) -> Int {
        Self.indexingWorkerCount(
            staticProfile: capabilities.staticProfile,
            dynamic: capabilities.dynamicConditions,
            itemCount: itemCount,
            totalBytes: totalBytes,
            isExternalHelper: isExternalHelper
        )
    }

    public static func compute(
        staticProfile: StaticHardwareProfile,
        dynamic: DynamicSystemConditions
    ) -> ResourceBudgets {
        let ramGB = max(8, staticProfile.physicalMemoryGB)

        let baseDocs = min(24, max(3, ramGB / 3))
        let maxDocs: Int
        switch dynamic.memoryPressure {
        case .normal:
            maxDocs = baseDocs
        case .warning:
            maxDocs = max(1, baseDocs / 2)
        case .critical:
            maxDocs = 1
        }

        let baseThumbMB = min(192, max(16, ramGB * 3))
        let thumbBytes: Int
        let baseThumbCount = min(960, max(96, ramGB * 15))
        let thumbCount: Int
        switch dynamic.memoryPressure {
        case .normal:
            thumbBytes = baseThumbMB * 1024 * 1024
            thumbCount = baseThumbCount
        case .warning:
            thumbBytes = max(8, baseThumbMB / 2) * 1024 * 1024
            thumbCount = max(48, baseThumbCount / 2)
        case .critical:
            thumbBytes = 4 * 1024 * 1024
            thumbCount = 24
        }

        let prefetchRadius: Int
        if dynamic.memoryPressure != .normal || dynamic.thermalState == .serious || dynamic.thermalState == .critical {
            prefetchRadius = 0
        } else if dynamic.thermalState == .fair || dynamic.isLowPowerMode || dynamic.powerSource == .battery {
            prefetchRadius = 1
        } else {
            prefetchRadius = 2
        }

        let ocrConcurrency: Int
        if ramGB < 16 || dynamic.isLowPowerMode || dynamic.memoryPressure != .normal
            || dynamic.thermalState == .serious || dynamic.thermalState == .critical {
            ocrConcurrency = 1
        } else {
            ocrConcurrency = min(2, max(1, staticProfile.performanceCores / 2))
        }

        let keepScratch = (dynamic.memoryPressure == .normal && !dynamic.isLowPowerMode)

        let batchPauseMs: Int
        switch dynamic.thermalState {
        case .nominal, .fair:
            batchPauseMs = 0
        case .serious:
            batchPauseMs = 5
        case .critical:
            batchPauseMs = 15
        @unknown default:
            batchPauseMs = 0
        }

        let helperMinItems = (dynamic.memoryPressure != .normal) ? 4 : 12
        let helperMinBytes: UInt64 = (dynamic.memoryPressure != .normal) ? (2 * 1024 * 1024) : (6 * 1024 * 1024)

        return ResourceBudgets(
            maxResidentCleanDocuments: maxDocs,
            thumbnailCacheByteLimit: thumbBytes,
            thumbnailCacheCountLimit: thumbCount,
            thumbnailPrefetchRadius: prefetchRadius,
            ocrMaxConcurrency: ocrConcurrency,
            keepOCRScratchBuffer: keepScratch,
            indexingBatchPauseMs: batchPauseMs,
            helperMinItemCount: helperMinItems,
            helperMinTotalBytes: helperMinBytes
        )
    }

    public static func indexingWorkerCount(
        staticProfile: StaticHardwareProfile,
        dynamic: DynamicSystemConditions,
        itemCount: Int,
        totalBytes: UInt64,
        isExternalHelper: Bool
    ) -> Int {
        guard itemCount >= 3 else { return 1 }

        let perfCores = max(1, staticProfile.performanceCores)
        let baseCap: Int
        if isExternalHelper || totalBytes < 4 * 1024 * 1024 {
            baseCap = min(8, max(2, perfCores))
        } else {
            baseCap = staticProfile.physicalMemoryGB <= 8 ? 2 : min(6, max(2, perfCores))
        }

        var effectiveCap = baseCap
        if dynamic.thermalState == .critical || dynamic.memoryPressure == .critical {
            effectiveCap = 1
        } else if dynamic.thermalState == .serious || dynamic.isLowPowerMode || dynamic.memoryPressure == .warning {
            effectiveCap = max(1, baseCap / 2)
        } else if dynamic.thermalState == .fair {
            effectiveCap = max(2, baseCap - 1)
        }

        return min(itemCount, max(1, effectiveCap))
    }
}

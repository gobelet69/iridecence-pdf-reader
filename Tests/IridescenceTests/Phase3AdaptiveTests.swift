import AppKit
import Foundation
import PDFKit
import UniformTypeIdentifiers
import XCTest
@testable import IridescenceCore

final class Phase3AdaptiveTests: XCTestCase {

    func testHardwareCapabilitiesStaticProfileSanity() {
        let profile = HardwareCapabilities.shared.staticProfile
        XCTAssertGreaterThan(profile.physicalMemoryBytes, 0)
        XCTAssertGreaterThanOrEqual(profile.physicalMemoryGB, 1)
        XCTAssertGreaterThanOrEqual(profile.totalCores, 1)
        XCTAssertGreaterThanOrEqual(profile.performanceCores, 1)
        XCTAssertGreaterThanOrEqual(profile.cacheLineBytes, 64)
        XCTAssertGreaterThanOrEqual(profile.vmPageBytes, 4096)
        XCTAssertTrue(profile.armFeatures.neon)
        XCTAssertFalse(profile.cpuBrand.isEmpty)
    }

    func testAdaptiveResourcePolicyScalesAcrossMemoryAndConditions() {
        func makeProfile(ramGB: Int, perfCores: Int) -> StaticHardwareProfile {
            StaticHardwareProfile(
                physicalMemoryBytes: UInt64(ramGB) * 1_073_741_824,
                physicalMemoryGB: ramGB,
                totalCores: perfCores * 2,
                performanceCores: perfCores,
                efficiencyCores: perfCores,
                cacheLineBytes: 128,
                vmPageBytes: 16384,
                l1DataCacheBytes: 65536,
                l2CacheBytes: 4_194_304,
                cpuBrand: "Apple Silicon Test",
                armFeatures: ARM64FeatureSet(neon: true, fp16: true, dotprod: true, lse: true, bf16: false, i8mm: false, sme: false),
                gpuName: "Test GPU",
                gpuHasUnifiedMemory: true,
                gpuRecommendedMaxWorkingSetBytes: UInt64(ramGB / 2) * 1_073_741_824,
                osVersionString: "26.0.0"
            )
        }

        let nominalAC = DynamicSystemConditions(thermalState: .nominal, memoryPressure: .normal, isLowPowerMode: false, powerSource: .ac)
        let b8 = AdaptiveResourcePolicy.compute(staticProfile: makeProfile(ramGB: 8, perfCores: 4), dynamic: nominalAC)
        let b16 = AdaptiveResourcePolicy.compute(staticProfile: makeProfile(ramGB: 16, perfCores: 4), dynamic: nominalAC)
        let b24 = AdaptiveResourcePolicy.compute(staticProfile: makeProfile(ramGB: 24, perfCores: 6), dynamic: nominalAC)
        let b32 = AdaptiveResourcePolicy.compute(staticProfile: makeProfile(ramGB: 32, perfCores: 8), dynamic: nominalAC)
        let b64 = AdaptiveResourcePolicy.compute(staticProfile: makeProfile(ramGB: 64, perfCores: 12), dynamic: nominalAC)
        let b128 = AdaptiveResourcePolicy.compute(staticProfile: makeProfile(ramGB: 128, perfCores: 16), dynamic: nominalAC)

        XCTAssertEqual(b8.maxResidentCleanDocuments, 3)
        XCTAssertGreaterThan(b16.maxResidentCleanDocuments, b8.maxResidentCleanDocuments)
        XCTAssertGreaterThan(b24.maxResidentCleanDocuments, b16.maxResidentCleanDocuments)
        XCTAssertGreaterThan(b32.maxResidentCleanDocuments, b24.maxResidentCleanDocuments)
        XCTAssertGreaterThan(b64.maxResidentCleanDocuments, b32.maxResidentCleanDocuments)
        XCTAssertEqual(b128.maxResidentCleanDocuments, 24)

        XCTAssertLessThan(b8.thumbnailCacheByteLimit, b32.thumbnailCacheByteLimit)
        XCTAssertLessThan(b32.thumbnailCacheByteLimit, b64.thumbnailCacheByteLimit)
        XCTAssertEqual(b8.indexingBatchPauseMs, 0)

        let seriousMemWarn = DynamicSystemConditions(thermalState: .serious, memoryPressure: .warning, isLowPowerMode: false, powerSource: .battery)
        let bWarn = AdaptiveResourcePolicy.compute(staticProfile: makeProfile(ramGB: 16, perfCores: 6), dynamic: seriousMemWarn)
        XCTAssertLessThan(bWarn.maxResidentCleanDocuments, b16.maxResidentCleanDocuments)
        XCTAssertLessThan(bWarn.thumbnailCacheByteLimit, b16.thumbnailCacheByteLimit)
        XCTAssertEqual(bWarn.thumbnailPrefetchRadius, 0)
        XCTAssertEqual(bWarn.indexingBatchPauseMs, 5)
        XCTAssertFalse(bWarn.keepOCRScratchBuffer)

        let critical = DynamicSystemConditions(thermalState: .critical, memoryPressure: .critical, isLowPowerMode: true, powerSource: .battery)
        let bCrit = AdaptiveResourcePolicy.compute(staticProfile: makeProfile(ramGB: 64, perfCores: 12), dynamic: critical)
        XCTAssertEqual(bCrit.maxResidentCleanDocuments, 1)
        XCTAssertEqual(bCrit.thumbnailCacheByteLimit, 4 * 1024 * 1024)
        XCTAssertEqual(bCrit.indexingBatchPauseMs, 15)

        let wNominal = AdaptiveResourcePolicy.indexingWorkerCount(staticProfile: makeProfile(ramGB: 8, perfCores: 4), dynamic: nominalAC, itemCount: 100, totalBytes: 20_000_000, isExternalHelper: true)
        let wCritical = AdaptiveResourcePolicy.indexingWorkerCount(staticProfile: makeProfile(ramGB: 8, perfCores: 4), dynamic: critical, itemCount: 100, totalBytes: 20_000_000, isExternalHelper: true)
        XCTAssertEqual(wNominal, 4)
        XCTAssertEqual(wCritical, 1)
    }

    @MainActor
    func testTabBarViewReusesPillsAcrossTabSwitches() {
        let tm = TabManager()
        for i in 0..<4 {
            _ = tm.addTab(path: "/tmp/nonexistent_tab_\(i).pdf", title: "Doc \(i)", document: nil, mode: .standaloneDocument)
        }
        let bar = TabBarView(frame: NSRect(x: 0, y: 0, width: 900, height: 34))
        bar.layoutSubtreeIfNeeded()
        bar.rebuild(from: tm)
        let initialIDs = bar.pillViewsForTesting.map(ObjectIdentifier.init)
        XCTAssertEqual(initialIDs.count, 4)

        tm.activeIndex = 1
        bar.rebuild(from: tm)
        let afterSwitchIDs = bar.pillViewsForTesting.map(ObjectIdentifier.init)
        XCTAssertEqual(initialIDs, afterSwitchIDs, "Switching active tab should reuse pill NSViews in-place")
    }

    func testTabManagerProtectsDisplayedDocumentFromEviction() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("p3_tm_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        var urls: [URL] = []
        var docs: [PDFDocument] = []
        for i in 0..<6 {
            let u = tmpDir.appendingPathComponent("p_\(i).pdf")
            let d = PDFDocument()
            let img = NSImage(size: NSSize(width: 200, height: 200), flipped: false) { r in
                NSColor.white.setFill(); r.fill(); return true
            }
            d.insert(PDFPage(image: img)!, at: 0)
            d.write(to: u)
            urls.append(u)
            docs.append(PDFDocument(url: u)!)
        }

        let tm = TabManager()
        for i in 0..<6 {
            _ = tm.addTab(path: urls[i].path, title: "P\(i)", document: docs[i], mode: .standaloneDocument, deferBudgetEnforcement: true)
        }
        let protectedDoc = docs[0]
        tm.enforceResidentDocumentBudget(protecting: protectedDoc)
        XCTAssertTrue(tm.tabs[0].hasLoadedDocument, "Protected document must not be evicted while still displayed")
        XCTAssertTrue(tm.tabs[5].hasLoadedDocument, "Active tab document must remain loaded")
    }

    func testOCRServiceGrayscaleCVPixelBufferAccuracy() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("p3_ocr_test_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let pdfURL = tmpDir.appendingPathComponent("ocr_multilang.pdf")
        var media = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let ctx = CGContext(pdfURL as CFURL, mediaBox: &media, nil) else {
            XCTFail("Failed to create synthetic PDF")
            return
        }
        ctx.beginPDFPage(nil)
        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        NSColor.white.setFill()
        media.fill()
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 22),
            .foregroundColor: NSColor.black
        ]
        ("Iridescence Adaptive Engine 2026" as NSString).draw(at: NSPoint(x: 56, y: 680), withAttributes: attrs)
        ("Résumé : cœur, façade, château, naïve" as NSString).draw(at: NSPoint(x: 56, y: 630), withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
        ctx.endPDFPage()
        ctx.closePDF()

        let doc = try XCTUnwrap(PDFDocument(url: pdfURL))
        let page = try XCTUnwrap(doc.page(at: 0))
        let res = try OCRService.recognizeText(on: page, pageIndex: 0, recognitionLevel: .accurate)
        OCRService.releaseScratchBuffer()

        XCTAssertTrue(res.text.contains("Iridescence"))
        XCTAssertTrue(res.text.contains("2026"))
        XCTAssertTrue(res.text.contains("Résumé"))
        XCTAssertTrue(res.text.contains("façade"))
    }

    @MainActor
    func testOpenPanelReusedAndReconfiguredCleanly() {
        let savedTabsEnabled = SettingsManager.shared.documentTabsEnabled
        defer { SettingsManager.shared.documentTabsEnabled = savedTabsEnabled }

        let app = AppDelegate()
        SettingsManager.shared.documentTabsEnabled = true
        let pdfPanel = app.preparedOpenPanel(forFolders: false)
        XCTAssertTrue(pdfPanel.canChooseFiles)
        XCTAssertFalse(pdfPanel.canChooseDirectories)
        XCTAssertTrue(pdfPanel.allowsMultipleSelection)
        XCTAssertEqual(pdfPanel.allowedContentTypes, [.pdf])

        let folderPanel = app.preparedOpenPanel(forFolders: true)
        XCTAssertTrue(pdfPanel === folderPanel, "Expected cached NSOpenPanel instance to be reused")
        XCTAssertFalse(folderPanel.canChooseFiles)
        XCTAssertTrue(folderPanel.canChooseDirectories)
        XCTAssertFalse(folderPanel.allowsMultipleSelection)
        XCTAssertTrue(folderPanel.allowedContentTypes.isEmpty)

        SettingsManager.shared.documentTabsEnabled = false
        let pdfPanel2 = app.preparedOpenPanel(forFolders: false)
        XCTAssertTrue(pdfPanel === pdfPanel2, "Expected cached NSOpenPanel instance to be reused")
        XCTAssertTrue(pdfPanel2.canChooseFiles)
        XCTAssertFalse(pdfPanel2.canChooseDirectories)
        XCTAssertFalse(pdfPanel2.allowsMultipleSelection)
        XCTAssertEqual(pdfPanel2.allowedContentTypes, [.pdf])
    }
}

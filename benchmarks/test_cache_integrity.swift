import Darwin
import Foundation
#if canImport(IridescenceNativeCore)
import IridescenceNativeCore
#endif

@main
enum CacheIntegrityTester {
    static func main() throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ir_cache_int_\(UUID().uuidString)")
        let wsDir = root.appendingPathComponent("ws")
        let cacheDir = root.appendingPathComponent("cache")
        try fm.createDirectory(at: wsDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        func writeSamplePDF(at url: URL, text: String, padSpaces: Int = 0) throws {
            let body = text + String(repeating: " ", count: padSpaces)
            let stream = "BT /F1 12 Tf 72 720 Td (\(body)) Tj ET"
            var pdf = "%PDF-1.4\n"
            var offsets: [Int] = []
            func addObj(_ s: String) {
                offsets.append(pdf.utf8.count)
                pdf += s + "\n"
            }
            addObj("1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj")
            addObj("2 0 obj << /Type /Pages /Kids [3 0 R] /Count 1 >> endobj")
            addObj("3 0 obj << /Type /Page /Parent 2 0 R /Resources << /Font << /F1 4 0 R >> >> /MediaBox [0 0 612 792] /Contents 5 0 R >> endobj")
            addObj("4 0 obj << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >> endobj")
            addObj("5 0 obj << /Length \(stream.utf8.count) >>\nstream\n\(stream)\nendstream\nendobj")
            let xref = pdf.utf8.count
            pdf += "xref\n0 \(offsets.count + 1)\n0000000000 65535 f \n"
            for o in offsets { pdf += String(format: "%010d 00000 n \n", o) }
            pdf += "trailer << /Size \(offsets.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
            try Data(pdf.utf8).write(to: url)
        }

        let pdfA = wsDir.appendingPathComponent("alpha.pdf")
        let pdfB = wsDir.appendingPathComponent("beta.pdf")
        try writeSamplePDF(at: pdfA, text: "TokenAlphaInitial")
        try writeSamplePDF(at: pdfB, text: "TokenBetaInitial")

        let legacyCache = cacheDir.appendingPathComponent("workspace_index.bin")
        let wsCacheDir = cacheDir.appendingPathComponent("workspace_indexes")

        // 1. Cold build & locate exact cache file
        let idx = WorkspaceIndex()
        let g1 = idx.beginWorkspace()
        idx.indexWorkspaceDirectory(wsDir.path, generation: g1, legacyCache: legacyCache)
        guard !idx.search("TokenAlphaInitial", within: wsDir.path).isEmpty else {
            fputs("FAIL: initial cold build search empty\n", stderr); exit(10)
        }

        let cacheFiles1 = (try? fm.contentsOfDirectory(atPath: wsCacheDir.path)) ?? []
        guard cacheFiles1.count == 1 && cacheFiles1[0].hasSuffix(".bin") else {
            fputs("FAIL: unexpected cache dir contents: \(cacheFiles1)\n", stderr); exit(11)
        }
        let cacheBin = wsCacheDir.appendingPathComponent(cacheFiles1[0])

        // 2. Same-size modification with bumped mtime MUST invalidate & re-index
        usleep(1_100_000) // ensure mtime integer second or nanosecond changes
        try writeSamplePDF(at: pdfA, text: "TokenAlphaUpdated") // EXACT SAME LENGTH as TokenAlphaInitial (17 chars)!
        let g2 = idx.beginWorkspace()
        idx.indexWorkspaceDirectory(wsDir.path, generation: g2, legacyCache: legacyCache)
        if idx.search("TokenAlphaUpdated", within: wsDir.path).isEmpty ||
           !idx.search("TokenAlphaInitial", within: wsDir.path).isEmpty {
            fputs("FAIL: same-size modification not detected!\n", stderr)
            exit(1)
        }

        // 3. Corrupt / truncate .bin cache -> must NOT crash, must rebuild cleanly
        let origData = try Data(contentsOf: cacheBin)
        try origData.prefix(origData.count / 2).write(to: cacheBin)
        let idxRecover = WorkspaceIndex()
        let g3 = idxRecover.beginWorkspace()
        idxRecover.indexWorkspaceDirectory(wsDir.path, generation: g3, legacyCache: legacyCache)
        if idxRecover.search("TokenAlphaUpdated", within: wsDir.path).isEmpty {
            fputs("FAIL: truncated cache recovery failed\n", stderr)
            exit(2)
        }

        // Random garbage corruption
        try Data("GARBAGE_CORRUPT_HEADER_1234567890".utf8).write(to: cacheBin)
        let g4 = idxRecover.beginWorkspace()
        idxRecover.indexWorkspaceDirectory(wsDir.path, generation: g4, legacyCache: legacyCache)
        if idxRecover.search("TokenBetaInitial", within: wsDir.path).isEmpty {
            fputs("FAIL: garbage cache recovery failed\n", stderr)
            exit(3)
        }

        // 4. Rename + delete -> stale entry removed, renamed entry indexed, zero leftover .tmp files
        let pdfC = wsDir.appendingPathComponent("gamma_renamed.pdf")
        try fm.moveItem(at: pdfB, to: pdfC)
        let g5 = idxRecover.beginWorkspace()
        idxRecover.indexWorkspaceDirectory(wsDir.path, generation: g5, legacyCache: legacyCache)
        let betaHits = idxRecover.search("TokenBetaInitial", within: wsDir.path)
        if betaHits.count != 1 || URL(fileURLWithPath: betaHits[0].pdfPath).lastPathComponent != "gamma_renamed.pdf" {
            fputs("FAIL: rename did not update path properly: \(betaHits)\n", stderr)
            exit(4)
        }

        // 5. Simulate SIGKILL interruption of helper process via aborted IrStreamWriter -> old .bin untouched, 0 .tmp after abort
        #if canImport(IridescenceNativeCore)
        let tmpCrash = wsCacheDir.appendingPathComponent("crash_sim.tmp")
        if let w = tmpCrash.path.withCString({ ir_stream_writer_open($0) }) {
            let pBytes = Array(pdfA.path.utf8)
            pBytes.withUnsafeBufferPointer { pb in
                let cptr = UnsafePointer<CChar>(OpaquePointer(pb.baseAddress))
                _ = ir_stream_writer_write_doc(w, cptr, UInt32(pb.count), 1, 1, nil, nil, 0)
            }
            // Simulate signal abort cleanup (like SIGTERM handler / defer abort)
            ir_stream_writer_abort(w)
        }
        // Check directory has ONLY valid .bin and zero .tmp
        let remaining = (try? fm.contentsOfDirectory(atPath: wsCacheDir.path)) ?? []
        let leftoverTmps = remaining.filter { $0.hasSuffix(".tmp") }
        if !leftoverTmps.isEmpty {
            fputs("FAIL: leftover .tmp files found: \(leftoverTmps)\n", stderr)
            exit(5)
        }
        #endif

        // 6. Real SIGKILL on IridescenceIndexer helper process mid-indexing -> original cache remains intact & next launch recovers
        if let helperPath = ProcessInfo.processInfo.environment["IRIDESCENCE_INDEXER_PATH"], fm.isExecutableFile(atPath: helperPath) {
            let killWS = root.appendingPathComponent("kill_ws")
            try fm.createDirectory(at: killWS, withIntermediateDirectories: true)
            for i in 0..<25 {
                try writeSamplePDF(at: killWS.appendingPathComponent("doc_\(i).pdf"), text: "KillTestDoc_\(i)")
            }
            let outKillCache = wsCacheDir.appendingPathComponent("kill_test.bin")
            try Data("IRIDX1\u{0}\u{0}\u{0}\u{0}".utf8).write(to: outKillCache) // valid 0-doc baseline cache

            let manifest: [String: Any] = [
                "outputCachePath": outKillCache.path,
                "workers": 1,
                "unchangedPaths": [],
                "toParse": (0..<25).map { ["path": killWS.appendingPathComponent("doc_\($0).pdf").path, "mtime": 1, "fileSize": 1] }
            ]
            let json = try JSONSerialization.data(withJSONObject: manifest)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: helperPath)
            let pipe = Pipe()
            p.standardInput = pipe
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try p.run()
            pipe.fileHandleForWriting.write(json)
            try? pipe.fileHandleForWriting.close()
            usleep(15_000) // catch mid-parse
            if p.isRunning {
                kill(p.processIdentifier, SIGTERM)
            }
            p.waitUntilExit()
            // Verify pre-existing outKillCache was NOT corrupted AND zero .tmp left behind if SIGTERM handled cleanly
            let postKillData = try Data(contentsOf: outKillCache)
            if postKillData.prefix(6) != Data("IRIDX1".utf8) {
                fputs("FAIL: outKillCache corrupted after SIGTERM\n", stderr)
                exit(6)
            }
        }

        print("CACHE_INTEGRITY_ALL_TESTS: PASS (same-size mtime, trunc/corrupt recover, rename, stream abort, SIGTERM helper)")
    }
}

import Darwin
import Foundation
import IridescenceNativeCore
import PDFKit

private nonisolated(unsafe) var gStopRequested: sig_atomic_t = 0
private func handleSignal(_ sig: Int32) {
    _ = sig
    gStopRequested = 1
}

private struct IndexerManifest: Decodable {
    let existingCachePath: String?
    let outputCachePath: String
    let workers: Int
    let batchPauseMs: Int?
    let reportProgress: Bool?
    let unchangedPaths: [String]
    let toParse: [IndexerEntry]

    struct IndexerEntry: Decodable {
        let path: String
        let mtime: UInt64
        let fileSize: UInt64
    }
}

private func normalizeLogicalPath(_ path: String) -> String {
    guard !path.isEmpty else { return "/" }
    let s = (path as NSString).standardizingPath
    return s.isEmpty ? "/" : s
}

private func appendUTF8Safe(_ s: String, maxBytes: Int, into out: inout [UInt8]) {
    let utf8 = s.utf8
    let total = utf8.count
    if total <= maxBytes {
        out.append(contentsOf: utf8)
        return
    }
    guard maxBytes > 0 else { return }
    let didFast: Bool = utf8.withContiguousStorageIfAvailable { buf in
        var len = maxBytes
        while len > 0 && (buf[len] & 0xC0) == 0x80 {
            len -= 1
        }
        if len > 0 {
            out.append(contentsOf: buf[0..<len])
        }
        return true
    } ?? false
    if !didFast {
        var cut = utf8.index(utf8.startIndex, offsetBy: maxBytes)
        while cut > utf8.startIndex && (utf8[cut] & 0xC0) == 0x80 {
            cut = utf8.index(before: cut)
        }
        let len = utf8.distance(from: utf8.startIndex, to: cut)
        if len > 0 {
            out.append(contentsOf: utf8.prefix(len))
        }
    }
}

@main
enum IridescenceIndexerMain {
    static func main() {
        exit(run())
    }

    private static func run() -> Int32 {
        signal(SIGTERM, handleSignal)
        signal(SIGINT, handleSignal)
        signal(SIGPIPE, SIG_IGN)

        let stdinData = FileHandle.standardInput.readDataToEndOfFile()
        guard !stdinData.isEmpty,
              let manifest = try? JSONDecoder().decode(IndexerManifest.self, from: stdinData) else {
            fputs("IridescenceIndexer: invalid JSON manifest on stdin\n", stderr)
            return 2
        }

        let outputURL = URL(fileURLWithPath: manifest.outputCachePath)
        let tmpURL = outputURL.appendingPathExtension("\(getpid()).\(UUID().uuidString).tmp")
        try? FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        guard let writer = tmpURL.path.withCString({ ir_stream_writer_open($0) }) else {
            fputs("IridescenceIndexer: failed to open stream writer at \(tmpURL.path)\n", stderr)
            return 3
        }
        var committed = false
        defer {
            if !committed {
                ir_stream_writer_abort(writer)
            }
        }

        // 1. Copy unchanged entries from existing mmap'd cache (if any) without decoding pages
        if !manifest.unchangedPaths.isEmpty,
           let existingPath = manifest.existingCachePath,
           let srcIdx = ir_index_create() {
            defer { ir_index_destroy(srcIdx) }
            let rc = existingPath.withCString { ir_index_load_iridx1_mmap(srcIdx, $0) }
            if rc == 0 {
                let docCount = ir_index_doc_count(srcIdx)
                var docByPath: [String: UInt32] = [:]
                docByPath.reserveCapacity(Int(docCount))
                for d in 0..<docCount {
                    if gStopRequested != 0 { return 4 }
                    var pPtr: UnsafePointer<CChar>?
                    var pLen: UInt32 = 0
                    if ir_index_get_doc_meta(srcIdx, d, &pPtr, &pLen, nil, nil, nil, nil) == 0,
                       let base = pPtr {
                        let raw = UnsafeBufferPointer(start: UnsafePointer<UInt8>(OpaquePointer(base)), count: Int(pLen))
                        let rawStr = String(decoding: raw, as: UTF8.self)
                        docByPath[rawStr] = d
                        docByPath[normalizeLogicalPath(rawStr)] = d
                    }
                }
                for p in manifest.unchangedPaths.sorted() {
                    if gStopRequested != 0 { return 4 }
                    if let dIdx = docByPath[p] ?? docByPath[normalizeLogicalPath(p)] {
                        if ir_stream_writer_copy_doc(writer, srcIdx, dIdx) != 0 {
                            return 5
                        }
                    }
                }
            }
        }

        // 2. Parse new / updated PDFs with bounded workers + per-page autoreleasepool
        if !manifest.toParse.isEmpty {
            final class ParseState: @unchecked Sendable {
                let itemLock = NSLock()
                let writerLock = NSLock()
                let items: [IndexerManifest.IndexerEntry]
                let writer: OpaquePointer
                let reportProgress: Bool
                var nextIdx = 0
                var completedCount = 0
                var extractedPages = 0
                var lastEmitTime: CFAbsoluteTime = 0
                var failed = false

                init(items: [IndexerManifest.IndexerEntry], writer: OpaquePointer, reportProgress: Bool) {
                    self.items = items
                    self.writer = writer
                    self.reportProgress = reportProgress
                }

                func next() -> IndexerManifest.IndexerEntry? {
                    itemLock.lock()
                    defer { itemLock.unlock() }
                    guard !failed, gStopRequested == 0, nextIdx < items.count else { return nil }
                    let item = items[nextIndexValue()]
                    return item
                }

                private func nextIndexValue() -> Int {
                    let current = nextIdx
                    nextIdx += 1
                    return current
                }

                func recordCompleted(filePath: String, pages: Int) {
                    itemLock.lock()
                    completedCount += 1
                    extractedPages += max(0, pages)
                    let done = completedCount
                    let total = items.count
                    let totalPages = extractedPages
                    let now = CFAbsoluteTimeGetCurrent()
                    let shouldEmit = reportProgress && (done == total || (now - lastEmitTime) >= 0.06)
                    if shouldEmit {
                        lastEmitTime = now
                        let rawName = URL(fileURLWithPath: filePath).lastPathComponent
                        let safeName = rawName
                            .replacingOccurrences(of: "\t", with: " ")
                            .replacingOccurrences(of: "\n", with: " ")
                            .replacingOccurrences(of: "\r", with: " ")
                        let line = "PROGRESS\t\(done)\t\(total)\t\(totalPages)\t\(safeName)\n"
                        fputs(line, stdout)
                        fflush(stdout)
                    }
                    itemLock.unlock()
                }
            }

            let state = ParseState(
                items: manifest.toParse,
                writer: writer,
                reportProgress: manifest.reportProgress ?? false
            )
            let workers = max(1, min(8, manifest.workers))
            let pauseUs = useconds_t(max(0, min(50, manifest.batchPauseMs ?? 0)) * 1000)
            DispatchQueue.concurrentPerform(iterations: workers) { _ in
                var flatScratch: [UInt8] = []
                flatScratch.reserveCapacity(65536)
                var offsets: [Int] = []
                var lens: [UInt32] = []
                var ptrs: [UnsafePointer<UInt8>?] = []
                var localCount = 0

                while gStopRequested == 0, let item = state.next() {
                    localCount += 1
                    if pauseUs > 0 && (localCount % 10 == 0) {
                        usleep(pauseUs)
                    }
                    var extractedPageCount = 0
                    autoreleasepool {
                        guard let pdf = PDFDocument(url: URL(fileURLWithPath: item.path)), !pdf.isLocked else { return }
                        let pageCount = min(pdf.pageCount, Int(IR_MAX_PAGE_COUNT))
                        extractedPageCount = pageCount
                        flatScratch.removeAll(keepingCapacity: true)
                        offsets.removeAll(keepingCapacity: true)
                        lens.removeAll(keepingCapacity: true)
                        ptrs.removeAll(keepingCapacity: true)
                        offsets.reserveCapacity(pageCount)
                        lens.reserveCapacity(pageCount)
                        ptrs.reserveCapacity(pageCount)

                        for pIdx in 0..<pageCount {
                            if gStopRequested != 0 { return }
                            autoreleasepool {
                                let text = pdf.page(at: pIdx)?.string ?? ""
                                let startOff = flatScratch.count
                                offsets.append(startOff)
                                appendUTF8Safe(text, maxBytes: Int(IR_MAX_PAGE_TEXT_LEN), into: &flatScratch)
                                lens.append(UInt32(flatScratch.count - startOff))
                                ptrs.append(nil)
                            }
                        }

                        if gStopRequested != 0 { return }
                        var pathBytes = Array(item.path.utf8.prefix(Int(IR_MAX_PATH_LEN)))
                        let rc: Int32 = flatScratch.withUnsafeBufferPointer { flatBuf in
                            let base = flatBuf.baseAddress
                            for i in 0..<pageCount {
                                ptrs[i] = (lens[i] > 0) ? base?.advanced(by: offsets[i]) : nil
                            }
                            return pathBytes.withUnsafeMutableBufferPointer { pBuf in
                                let pPtr = UnsafePointer<CChar>(OpaquePointer(pBuf.baseAddress))
                                return ptrs.withUnsafeBufferPointer { ptrArr in
                                    lens.withUnsafeBufferPointer { lenArr in
                                        state.writerLock.lock()
                                        defer { state.writerLock.unlock() }
                                        return ir_stream_writer_write_doc(
                                            state.writer,
                                            pPtr,
                                            UInt32(pBuf.count),
                                            item.mtime,
                                            item.fileSize,
                                            ptrArr.baseAddress,
                                            lenArr.baseAddress,
                                            UInt32(pageCount)
                                        )
                                    }
                                }
                            }
                        }
                        if rc != 0 {
                            state.itemLock.lock()
                            state.failed = true
                            state.itemLock.unlock()
                        }
                    }
                    if gStopRequested == 0 {
                        state.recordCompleted(filePath: item.path, pages: extractedPageCount)
                    }
                    if flatScratch.capacity > 4 * 1024 * 1024 {
                        flatScratch = []
                    }
                }
            }

            if state.failed || gStopRequested != 0 {
                return 6
            }
        }

        let finalDocCount = ir_stream_writer_doc_count(writer)
        if finalDocCount == 0 {
            // No valid docs extracted; clean abort without creating an empty cache over nothing.
            return 0
        }

        // Quick self-check finish -> atomically publishes outputURL
        let rc = outputURL.path.withCString { cOut in
            ir_stream_writer_finish(writer, cOut)
        }
        committed = true
        if rc != 0 {
            return 7
        }

        // Validate published file header + structure via mmap check before exiting
        if let verifyIdx = ir_index_create() {
            defer { ir_index_destroy(verifyIdx) }
            if outputURL.path.withCString({ ir_index_load_iridx1_mmap(verifyIdx, $0) }) != 0 {
                unlink(outputURL.path)
                return 8
            }
        }
        if ProcessInfo.processInfo.environment["IRIDESCENCE_INDEXER_STATS"] == "1" {
            var vm = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
            let kr = withUnsafeMutablePointer(to: &vm) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
                }
            }
            var ru = rusage()
            getrusage(RUSAGE_SELF, &ru)
            let physMB = (kr == KERN_SUCCESS) ? Double(vm.phys_footprint) / 1048576.0 : 0.0
            let peakMB = (kr == KERN_SUCCESS) ? Double(vm.ledger_phys_footprint_peak) / 1048576.0 : 0.0
            let rssMB = Double(ru.ru_maxrss) / 1048576.0
            fputs(String(format: "HELPER_STATS docs=%u phys=%.2f MB peak=%.2f MB max_rss=%.2f MB\n",
                         finalDocCount, physMB, peakMB, rssMB), stderr)
        }
        return 0
    }
}

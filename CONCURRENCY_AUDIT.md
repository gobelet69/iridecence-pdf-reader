# CONCURRENCY AUDIT — Races, Cancellation & Generation Isolation

**Sanitizer Runs Executed**:
- ThreadSanitizer (`swift test --sanitize=thread --filter Phase2HardeningTests`): **6/6 tests passed**, **0 data races** detected across Swift concurrency, GCD `DispatchQueue`, AppKit `@MainActor`, and C11 `IrNativeIndex` / `IrStreamWriter`.
- AddressSanitizer (`swift test --sanitize=address --filter ExtremeEngineTests`): **5/5 tests passed**, **0 memory safety violations**.

---

## 1. Audited Asynchronous Boundaries

| Component | Synchronization Mechanism | Cancellation & Generation Guard | Audit Verdict |
|---|---|---|---|
| **`WorkspaceIndex`** (`WorkspaceIndex.swift`) | `NSLock` protecting `nativeIndex`, `nativeEntries`, `workspaceGeneration`, and `sortedNativeCache` | Every indexing stage (`pathsByIdentity`, `toParse`, per-PDF, per-page, `mergeNative`, `ir_stream_writer_finish`, `loadNativeCacheFile`) checks `isCurrent(generation)` (`!Task.isCancelled && workspaceGeneration == generation`). Late writers never overwrite a newer workspace. | **SAFE** *(TSan verified via `testConcurrencyWorkspaceSwitchIsolationAndCancelledSearch`)* |
| **`IridescenceIndexer` Helper** (`IridescenceIndexer.swift`) | Separate address space; single worker lock (`writerLock`) serializing `ir_stream_writer_write_doc` | Parent polls `isCurrentCheck()` every 10 ms; invokes `proc.terminate()` (`SIGTERM`), waiting for clean helper abort (`unlink(.tmp)`). Zero shared pointers across processes. | **SAFE** *(Verified via `test_cache_integrity.swift` `SIGTERM` kill)* |
| **`PDFPageThumbnailController`** (`PDFPageThumbnailController.swift`) | Serial GCD queue (`thumbQueue`) owning `workerURL`, `workerCGPDF`, and `activeRenderGeneration`; `@MainActor` owns `NSCache`, `tableView`, `reloadGeneration` | `reload()` bumps `reloadGeneration` and dispatches `activeRenderGeneration = gen` synchronously onto `thumbQueue` ahead of queued cell render blocks; `@MainActor` write checks `self.reloadGeneration == gen && card.pageLabel.stringValue == ...` before updating reused cells. | **SAFE** *(No cross-thread access to non-sendable state)* |
| **`CommandPaletteController`** (`CommandPaletteController.swift`) | `@MainActor` (`updateSearch` + `queryGeneration`) + `PaletteFileIndexCache.lock` (`NSLock`) | `queryTask?.cancel()` + `queryGeneration = UUID()` at start of `updateSearch`; fixed `entries(for:)` to compare `[String] == [String]` atomically under lock. | **SAFE** |
| **`OCRService`** (`OCRService.swift`) | Stateless `VNRecognizeTextRequest` per call on rasterized `CGImage` (`NSImage` never mutated concurrently across threads) | Cooperative `Task.isCancelled` check before/between pages. | **SAFE** |
| **`AppDelegate` Memory Pressure** (`AppDelegate.swift`) | `DispatchSource.makeMemoryPressureSource(..., queue: .main)` | Main-queue eviction only touches clean `tabManager` state (`!tab.isEdited`), never evicts unsaved annotations. | **SAFE** |

---

## 2. Specific Race Conditions Tested

1. **Workspace switch mid-cold-index** (`Phase2HardeningTests.testConcurrencyWorkspaceSwitchIsolationAndCancelledSearch`): Detached indexing of 25 PDFs (`OldStaleToken`) cancelled mid-run via `beginWorkspace()` + indexing of `NewActiveToken`: `0` stale hits persisted, `10/10` new workspace hits returned, `0` TSan races.
2. **Search + lazy `IrBloom256` cache update (`ir_index_set_page_bloom256`)**: Always executes exclusively inside `WorkspaceIndex.lock.withLock`, serialized against concurrent `search`, `beginWorkspace`, and `loadNativeCacheFile`.
3. **Stream writer vs C index destruction**: `ir_stream_writer_finish` runs ONLY inside `lock.withLock` after `ir_index_clear` has released the previous `mmap` mapping and BEFORE reloading the new `.bin`.

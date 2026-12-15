import Foundation
import os
import Synchronization

@available(macOS 15.0, *)
func benchMutex(iters: Int) -> [Double] {
    let mutex = Mutex<Int>(0)
    var samples: [Double] = []
    for _ in 0..<15 {
        let t0 = DispatchTime.now().uptimeNanoseconds
        for i in 0..<iters {
            mutex.withLock { $0 &+= i }
        }
        let t1 = DispatchTime.now().uptimeNanoseconds
        samples.append(Double(t1 - t0) / Double(iters))
    }
    samples.sort()
    return samples
}

func benchNSLock(iters: Int) -> [Double] {
    let lock = NSLock()
    var val = 0
    var samples: [Double] = []
    for _ in 0..<15 {
        let t0 = DispatchTime.now().uptimeNanoseconds
        for i in 0..<iters {
            lock.lock()
            val &+= i
            lock.unlock()
        }
        let t1 = DispatchTime.now().uptimeNanoseconds
        samples.append(Double(t1 - t0) / Double(iters))
    }
    _ = val
    samples.sort()
    return samples
}

func benchUnfairLock(iters: Int) -> [Double] {
    var unfair = os_unfair_lock_s()
    var val = 0
    var samples: [Double] = []
    for _ in 0..<15 {
        let t0 = DispatchTime.now().uptimeNanoseconds
        for i in 0..<iters {
            os_unfair_lock_lock(&unfair)
            val &+= i
            os_unfair_lock_unlock(&unfair)
        }
        let t1 = DispatchTime.now().uptimeNanoseconds
        samples.append(Double(t1 - t0) / Double(iters))
    }
    _ = val
    samples.sort()
    return samples
}

let iters = 2_000_000
let nsl = benchNSLock(iters: iters)
let unf = benchUnfairLock(iters: iters)
let mtx = benchMutex(iters: iters)
print(String(format: "NSLock          median=%.2f ns/op  p95=%.2f ns/op", nsl[7], nsl[14]))
print(String(format: "os_unfair_lock  median=%.2f ns/op  p95=%.2f ns/op", unf[7], unf[14]))
print(String(format: "Swift Mutex     median=%.2f ns/op  p95=%.2f ns/op", mtx[7], mtx[14]))

import Foundation
import IOKit

enum Disk {
    /// Bytes read and written by physical disks since boot. Disk images are left out,
    /// because their traffic is already counted on the disk that stores them.
    static func counters() -> (read: UInt64, write: UInt64)? {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &it) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(it) }
        var read: UInt64 = 0, write: UInt64 = 0
        while case let e = IOIteratorNext(it), e != 0 {
            defer { IOObjectRelease(e) }
            let up = IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
            let proto = IORegistryEntrySearchCFProperty(e, kIOServicePlane, "Protocol Characteristics" as CFString, kCFAllocatorDefault, up) as? [String: Any]
            if proto?["Physical Interconnect"] as? String == "Virtual Interface" { continue }
            guard let s = IORegistryEntryCreateCFProperty(e, "Statistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any] else { continue }
            read += (s["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
            write += (s["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
        }
        return (read, write)
    }

    /// Same free space as Finder: includes space macOS can clear when it is needed.
    static func space() -> (free: UInt64, total: UInt64)? {
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]
        guard let v = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: keys),
              let free = v.volumeAvailableCapacityForImportantUsage, let total = v.volumeTotalCapacity else { return nil }
        return (UInt64(max(0, free)), UInt64(total))
    }
}

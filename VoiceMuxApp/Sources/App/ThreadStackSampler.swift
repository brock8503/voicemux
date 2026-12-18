#if DEBUG
import Darwin
import Foundation
import MachO

/// Reads every other thread's stack from the calling thread (`MainThreadStallWatch`). Each thread is suspended in
/// turn just long enough to copy its program counter, its return address and its frame-pointer chain into a buffer
/// made beforehand: nothing is allocated while a thread is stopped, as one stopped inside malloc would hold its lock.
/// Symbols come after every thread runs again, from the app's own symbol table (Swift's internal functions are not
/// exported, so `dladdr` misnames them) or `dladdr` for the system's.
enum ThreadStackSampler {
    struct ThreadStack: Sendable, CustomStringConvertible {
        var name: String
        var isMain: Bool
        var frames: [String]

        var description: String { "\(name)\(isMain ? " (main)" : ""): \(frames.count) frames" }
    }

    static let maxFrames = 64
    private static let lock = NSLock()

    /// Every thread but the caller's. The main thread is the task's first.
    static func sampleAllThreads() -> [ThreadStack] {
        lock.lock()
        defer { lock.unlock() }
        var list: thread_act_array_t?
        var count: mach_msg_type_number_t = 0
        guard task_threads(mach_task_self_, &list, &count) == KERN_SUCCESS, let list else { return [] }
        defer {
            for index in 0..<Int(count) { mach_port_deallocate(mach_task_self_, list[index]) }
            let size = vm_size_t(Int(count) * MemoryLayout<thread_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: list)), size)
        }
        let caller = pthread_mach_thread_np(pthread_self())
        let buffer = UnsafeMutablePointer<UInt>.allocate(capacity: maxFrames)
        defer { buffer.deallocate() }
        var sampled: [(stack: ThreadStack, addresses: [UInt])] = []
        for index in 0..<Int(count) where list[index] != caller {
            let thread = list[index]
            let pthread = pthread_from_mach_thread_np(thread)
            // Read before the thread stops: both can take the pthread list's lock.
            let name = pthread.map(threadName) ?? "thread"
            let stack = pthread.map(stackBounds)
            guard thread_suspend(thread) == KERN_SUCCESS else { continue }
            let found = readStack(thread, stack: stack, into: buffer)
            thread_resume(thread)
            let stopped = ThreadStack(name: name, isMain: index == 0, frames: [])
            sampled.append((stopped, Array(UnsafeBufferPointer(start: buffer, count: found))))
        }
        let symbols = Symbolizer()
        return sampled.map { stopped, addresses in
            var stack = stopped
            stack.frames = addresses.map(symbols.describe)
            return stack
        }
    }

    private static func threadName(_ thread: pthread_t) -> String {
        var name = [CChar](repeating: 0, count: 64)
        pthread_getname_np(thread, &name, name.count)
        let text = String(cString: name)
        return text.isEmpty ? "thread" : text
    }

    private static func stackBounds(_ thread: pthread_t) -> ClosedRange<UInt> {
        let top = UInt(bitPattern: pthread_get_stackaddr_np(thread))
        return (top - UInt(pthread_get_stacksize_np(thread)))...top
    }

    /// The stopped thread's pc, return address and frame chain into `buffer`; the count written. No allocation.
    private static func readStack(
        _ thread: thread_t, stack: ClosedRange<UInt>?, into buffer: UnsafeMutablePointer<UInt>
    ) -> Int {
        guard let registers = registers(thread) else { return 0 }
        var count = 0
        buffer[count] = registers.programCounter
        count += 1
        if let caller = registers.caller, caller != 0 {
            buffer[count] = caller
            count += 1
        }
        guard let stack else { return count }
        var frame = registers.framePointer
        while count < maxFrames, frame % 8 == 0, stack.contains(frame), stack.contains(frame + 16) {
            let words = UnsafePointer<UInt>(bitPattern: frame)!
            let returnAddress = words[1]
            guard returnAddress != 0 else { break }
            buffer[count] = returnAddress
            count += 1
            guard words[0] > frame else { break }
            frame = words[0]
        }
        return count
    }

    /// The thread's pc, the return address a frameless leaf (a syscall's stub) leaves, and its frame pointer.
    private struct Registers {
        var programCounter: UInt
        var caller: UInt?
        var framePointer: UInt
    }

    private static func registers(_ thread: thread_t) -> Registers? {
        #if arch(arm64)
        var state = arm_thread_state64_t()
        var count = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &state) {
            $0.withMemoryRebound(to: natural_t.self, capacity: Int(count)) {
                thread_get_state(thread, ARM_THREAD_STATE64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return Registers(programCounter: UInt(state.__pc), caller: UInt(state.__lr), framePointer: UInt(state.__fp))
        #elseif arch(x86_64)
        var state = x86_thread_state64_t()
        var count = mach_msg_type_number_t(MemoryLayout<x86_thread_state64_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &state) {
            $0.withMemoryRebound(to: natural_t.self, capacity: Int(count)) {
                thread_get_state(thread, x86_THREAD_STATE64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let returnAddress = UnsafePointer<UInt>(bitPattern: UInt(state.__rsp))?.pointee
        return Registers(programCounter: UInt(state.__rip), caller: returnAddress, framePointer: UInt(state.__rbp))
        #else
        return nil
        #endif
    }
}

/// Names a code address: image, symbol and offset.
private struct Symbolizer {
    private let bundlePath = Bundle.main.bundlePath

    func describe(_ address: UInt) -> String {
        var info = Dl_info()
        guard dladdr(UnsafeRawPointer(bitPattern: address), &info) != 0, let base = info.dli_fbase else {
            return String(format: "0x%lx", address)
        }
        let path = info.dli_fname.map { String(cString: $0) } ?? "?"
        let image = (path as NSString).lastPathComponent
        if path.hasPrefix(bundlePath), let (start, name) = SymbolTable.cached(base).nearest(address) {
            return "\(image) \(Demangler.demangle(name)) + \(address - start)"
        }
        if let symbol = info.dli_sname, let start = info.dli_saddr {
            return "\(image) \(Demangler.demangle(String(cString: symbol))) + \(address - UInt(bitPattern: start))"
        }
        return "\(image) + \(address - UInt(bitPattern: base))"
    }
}

/// An image's own symbols, sorted by address, read from its `LC_SYMTAB` in memory.
private final class SymbolTable: @unchecked Sendable {
    private let addresses: [UInt]
    private let names: [UnsafePointer<CChar>]
    private static let lock = NSLock()
    nonisolated(unsafe) private static var byImage: [UnsafeRawPointer: SymbolTable] = [:]

    static func cached(_ header: UnsafeRawPointer) -> SymbolTable {
        lock.lock()
        defer { lock.unlock() }
        if let table = byImage[header] { return table }
        let table = SymbolTable(header: header)
        byImage[header] = table
        return table
    }

    private init(header: UnsafeRawPointer) {
        var entries: [(UInt, UnsafePointer<CChar>)] = []
        if let layout = Self.layout(header) {
            let symbols = UnsafeRawPointer(bitPattern: layout.linkedit + UInt(layout.symtab.symoff))!
                .assumingMemoryBound(to: nlist_64.self)
            let strings = UnsafeRawPointer(bitPattern: layout.linkedit + UInt(layout.symtab.stroff))!
                .assumingMemoryBound(to: CChar.self)
            for index in 0..<Int(layout.symtab.nsyms) {
                let symbol = symbols[index]
                guard symbol.n_type & UInt8(N_STAB) == 0, symbol.n_type & UInt8(N_TYPE) == UInt8(N_SECT),
                      symbol.n_value != 0 else { continue }
                entries.append((UInt(symbol.n_value) + layout.slide, strings + Int(symbol.n_un.n_strx)))
            }
        }
        entries.sort { $0.0 < $1.0 }
        addresses = entries.map(\.0)
        names = entries.map(\.1)
    }

    /// The symbol at or below `address`.
    func nearest(_ address: UInt) -> (UInt, String)? {
        var low = 0, high = addresses.count
        while low < high {
            let middle = (low + high) / 2
            if addresses[middle] <= address { low = middle + 1 } else { high = middle }
        }
        guard low > 0 else { return nil }
        return (addresses[low - 1], String(cString: names[low - 1]))
    }

    private struct Layout {
        var slide: UInt
        var linkedit: UInt
        var symtab: symtab_command
    }

    private static func layout(_ header: UnsafeRawPointer) -> Layout? {
        let machHeader = header.loadUnaligned(as: mach_header_64.self)
        var command = header + MemoryLayout<mach_header_64>.size
        var text: segment_command_64?, linkedit: segment_command_64?, symtab: symtab_command?
        for _ in 0..<machHeader.ncmds {
            let load = command.loadUnaligned(as: load_command.self)
            if load.cmd == UInt32(LC_SEGMENT_64) {
                let segment = command.loadUnaligned(as: segment_command_64.self)
                let name = withUnsafeBytes(of: segment.segname) {
                    String(bytes: $0.prefix { $0 != 0 }, encoding: .utf8) ?? ""
                }
                if name == "__TEXT" { text = segment } else if name == "__LINKEDIT" { linkedit = segment }
            } else if load.cmd == UInt32(LC_SYMTAB) {
                symtab = command.loadUnaligned(as: symtab_command.self)
            }
            command += Int(load.cmdsize)
        }
        guard let text, let linkedit, let symtab else { return nil }
        let slide = UInt(bitPattern: header) &- UInt(text.vmaddr)
        return Layout(slide: slide, linkedit: slide &+ UInt(linkedit.vmaddr) &- UInt(linkedit.fileoff), symtab: symtab)
    }
}

/// Swift's own demangler, `swift_demangle` in the runtime; the name as it is when that is missing.
private enum Demangler {
    private typealias Function = @convention(c) (
        UnsafePointer<CChar>?, Int, UnsafeMutablePointer<CChar>?, UnsafeMutablePointer<Int>?, UInt32
    ) -> UnsafeMutablePointer<CChar>?

    private static let function: Function? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "swift_demangle")
        .map { unsafeBitCast($0, to: Function.self) }

    static func demangle(_ symbol: String) -> String {
        let name = symbol.hasPrefix("_$s") ? String(symbol.dropFirst()) : symbol
        guard name.hasPrefix("$s"), let function else { return symbol }
        let utf8 = Array(name.utf8CString)
        guard let demangled = function(utf8, utf8.count - 1, nil, nil, 0) else { return symbol }
        defer { free(demangled) }
        return String(cString: demangled)
    }
}
#endif

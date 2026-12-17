import Darwin
import Dispatch
import Foundation
import Synchronization

/// Owns a connected socket's descriptor and closes it once nothing can use it any more: the channel was
/// closed and its read source has finished. Until then the number stays this socket's, so a write can never
/// land in a file or connection that reused the number.
private final class SocketDescriptor: Sendable {
    private struct State {
        var closeRequested = false
        var readingFinished = false
        var isClosed = false
        /// A write failed or timed out, possibly halfway through a line: nothing more is written.
        var writeFailed = false
    }

    let number: Int32
    /// Held for every write and for closing, so the descriptor is never closed under a write.
    private let state = Mutex(State())

    init(number: Int32) {
        self.number = number
    }

    /// The read source has finished with the descriptor.
    func finishReading() {
        state.withLock { state in
            state.readingFinished = true
            closeIfUnused(&state)
        }
    }

    /// The channel was closed: no more writes.
    func requestClose() {
        state.withLock { state in
            state.closeRequested = true
            closeIfUnused(&state)
        }
    }

    /// Writes all of `bytes`, or throws: once closing was asked for, once an earlier write failed, or when
    /// the socket fails or its send timeout passes.
    func write(_ bytes: Data) throws {
        try state.withLock { state in
            guard !state.closeRequested, !state.writeFailed else {
                throw DaemonError("The connection to the background process is closed.")
            }
            do {
                try bytes.withUnsafeBytes { buffer in
                    var offset = 0
                    while offset < buffer.count {
                        let written = Darwin.write(number, buffer.baseAddress! + offset, buffer.count - offset)
                        if written < 0 {
                            if errno == EINTR {
                                continue
                            }
                            throw DaemonError.systemCall("Writing to the background process's socket")
                        }
                        offset += written
                    }
                }
            } catch {
                state.writeFailed = true
                throw error
            }
        }
    }

    private func closeIfUnused(_ state: inout State) {
        guard state.closeRequested, state.readingFinished, !state.isClosed else {
            return
        }
        state.isClosed = true
        Darwin.close(number)
    }
}

/// One connected Unix-domain stream socket, read and written as lines of JSON.
///
/// Reading happens on a dispatch source as data arrives; ``nextLine()`` and ``waitUntilClosed()`` wait for
/// it without blocking a thread. A write blocks until the bytes are handed to the socket, which for the few
/// short lines a request produces is at once, and gives up after the send timeout when the peer stopped
/// reading (a suspended client). The socket never raises SIGPIPE (`SO_NOSIGPIPE`): writing to a peer that
/// went away throws instead of killing the process. The descriptor stays open until ``close()``, even after
/// the peer closed its end.
final class DaemonChannel: Sendable {
    private struct ReadState {
        var buffer = Data()
        var reachedEnd = false
        var lineWaiter: CheckedContinuation<Data?, Never>?
        var closeWaiters: [Int: CheckedContinuation<Void, Never>] = [:]
        var nextWaiterNumber = 0

        /// The first whole line in the buffer, without its newline, removed from the buffer.
        mutating func takeLine() -> Data? {
            guard let newlineIndex = buffer.firstIndex(of: UInt8(ascii: "\n")) else {
                return nil
            }
            let line = Data(buffer[buffer.startIndex..<newlineIndex])
            buffer.removeSubrange(buffer.startIndex...newlineIndex)
            return line
        }
    }

    private let descriptor: SocketDescriptor
    private let readSource: any DispatchSourceRead
    private let state = Mutex(ReadState())
    private let isClosed = Mutex(false)

    /// Takes over `fileDescriptor`, a connected socket, and closes it when the channel closes.
    ///
    /// - Parameter sendTimeout: How long a write waits for a peer that stopped reading before it throws.
    init(fileDescriptor: Int32, sendTimeout: Duration = .seconds(10)) {
        let descriptor = SocketDescriptor(number: fileDescriptor)
        self.descriptor = descriptor
        var enabled: Int32 = 1
        setsockopt(fileDescriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
        let (seconds, attoseconds) = sendTimeout.components
        var timeout = timeval(tv_sec: Int(seconds), tv_usec: Int32(attoseconds / 1_000_000_000_000))
        setsockopt(fileDescriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        readSource = DispatchSource.makeReadSource(
            fileDescriptor: fileDescriptor, queue: DispatchQueue(label: "com.mxiris.device-use.daemon-channel"))
        readSource.setEventHandler { [weak self] in
            self?.readAvailableBytes()
        }
        readSource.setCancelHandler {
            descriptor.finishReading()
        }
        readSource.resume()
    }

    deinit {
        close()
    }

    /// Connects to the background process listening at `socketURL`.
    static func connect(toSocketAt socketURL: URL) throws -> DaemonChannel {
        let fileDescriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fileDescriptor >= 0 else {
            throw DaemonError.systemCall("Creating a socket")
        }
        do {
            var address = try socketAddress(for: socketURL)
            let result = withUnsafePointer(to: &address) { addressPointer in
                addressPointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { genericAddress in
                    Darwin.connect(fileDescriptor, genericAddress, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard result == 0 else {
                throw DaemonError.systemCall("Connecting to \(socketURL.path(percentEncoded: false))")
            }
        } catch {
            Darwin.close(fileDescriptor)
            throw error
        }
        return DaemonChannel(fileDescriptor: fileDescriptor)
    }

    /// The next line the peer wrote, without its newline; `nil` once the peer closed the connection, the
    /// channel was closed or the waiting task was cancelled.
    func nextLine() async -> Data? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Data?, Never>) in
                state.withLock { state in
                    if let line = state.takeLine() {
                        continuation.resume(returning: line)
                    } else if state.reachedEnd || Task.isCancelled {
                        continuation.resume(returning: nil)
                    } else {
                        state.lineWaiter = continuation
                    }
                }
            }
        } onCancel: {
            let waiter = state.withLock { state in
                defer { state.lineWaiter = nil }
                return state.lineWaiter
            }
            waiter?.resume(returning: nil)
        }
    }

    /// Returns once the peer closed the connection or the channel was closed, or when the waiting task is
    /// cancelled. Anything the peer writes meanwhile is kept for ``nextLine()``.
    func waitUntilClosed() async {
        let waiterNumber = state.withLock { state in
            defer { state.nextWaiterNumber += 1 }
            return state.nextWaiterNumber
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                state.withLock { state in
                    if state.reachedEnd || Task.isCancelled {
                        continuation.resume()
                    } else {
                        state.closeWaiters[waiterNumber] = continuation
                    }
                }
            }
        } onCancel: {
            let waiter = state.withLock { state in
                state.closeWaiters.removeValue(forKey: waiterNumber)
            }
            waiter?.resume()
        }
    }

    /// Writes `message` as one line of JSON. Throws after ``close()``, and after an earlier write failed.
    func write(_ message: some Encodable & Sendable) throws {
        try descriptor.write(try DaemonLine.encode(message))
    }

    /// Closes the socket. Waiting calls return as if the peer had closed it. Closing twice does nothing.
    func close() {
        let wasOpen = isClosed.withLock { closed in
            defer { closed = true }
            return !closed
        }
        guard wasOpen else {
            return
        }
        descriptor.requestClose()
        readSource.cancel()
        markEnd()
    }

    private func readAvailableBytes() {
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        let count = read(descriptor.number, &chunk, chunk.count)
        if count > 0 {
            let waiterAndLine = state.withLock { state -> (CheckedContinuation<Data?, Never>, Data)? in
                state.buffer.append(contentsOf: chunk[0..<count])
                guard let waiter = state.lineWaiter, let line = state.takeLine() else {
                    return nil
                }
                state.lineWaiter = nil
                return (waiter, line)
            }
            if let (waiter, line) = waiterAndLine {
                waiter.resume(returning: line)
            }
        } else if count == 0 || (errno != EAGAIN && errno != EINTR) {
            readSource.cancel()
            markEnd()
        }
    }

    private func markEnd() {
        let (lineWaiter, closeWaiters) = state.withLock { state in
            state.reachedEnd = true
            defer {
                state.lineWaiter = nil
                state.closeWaiters = [:]
            }
            return (state.lineWaiter, Array(state.closeWaiters.values))
        }
        lineWaiter?.resume(returning: nil)
        for waiter in closeWaiters {
            waiter.resume()
        }
    }

    /// The `sockaddr_un` for a path, which must fit the 104 bytes the address holds.
    static func socketAddress(for socketURL: URL) throws -> sockaddr_un {
        let path = socketURL.path(percentEncoded: false)
        var address = sockaddr_un()
        let pathCapacity = MemoryLayout.size(ofValue: address.sun_path)
        let pathBytes = Array(path.utf8)
        guard pathBytes.count < pathCapacity else {
            throw DaemonError("The socket path \(path) is longer than the \(pathCapacity - 1) bytes a Unix socket address holds.")
        }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { destination in
            destination.copyBytes(from: pathBytes)
        }
        return address
    }
}

/// The listening socket of the background process.
final class DaemonListener: Sendable {
    let socketURL: URL
    /// Every connection a client opens, until ``close()``.
    let connections: AsyncStream<DaemonChannel>
    private let connectionContinuation: AsyncStream<DaemonChannel>.Continuation
    private let acceptSource: any DispatchSourceRead
    /// The socket file's inode when it was bound, so ``close()`` removes the file only while it is still
    /// this listener's, not one a successor bound at the same path.
    private let boundInode: ino_t

    /// Binds and listens at `socketURL`, replacing a file already there; only call it once nothing answers
    /// at that path. The socket file is readable and writable by its owner only.
    init(socketURL: URL) throws {
        self.socketURL = socketURL
        let path = socketURL.path(percentEncoded: false)
        var address = try DaemonChannel.socketAddress(for: socketURL)
        let fileDescriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fileDescriptor >= 0 else {
            throw DaemonError.systemCall("Creating a socket")
        }
        unlink(path)
        let bindResult = withUnsafePointer(to: &address) { addressPointer in
            addressPointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { genericAddress in
                bind(fileDescriptor, genericAddress, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        var status = stat()
        // A full queue refuses connections as a dead process does, and a client then starts a second one; with
        // SOMAXCONN that takes more clients at once than ever drive one Mac's devices.
        guard bindResult == 0, chmod(path, 0o600) == 0, listen(fileDescriptor, SOMAXCONN) == 0, stat(path, &status) == 0 else {
            let error = DaemonError.systemCall("Listening at \(path)")
            Darwin.close(fileDescriptor)
            throw error
        }
        boundInode = status.st_ino
        _ = fcntl(fileDescriptor, F_SETFL, fcntl(fileDescriptor, F_GETFL) | O_NONBLOCK)
        (connections, connectionContinuation) = AsyncStream.makeStream(of: DaemonChannel.self)
        acceptSource = DispatchSource.makeReadSource(
            fileDescriptor: fileDescriptor, queue: DispatchQueue(label: "com.mxiris.device-use.daemon-listener"))
        let continuation = connectionContinuation
        acceptSource.setEventHandler {
            while true {
                let clientDescriptor = accept(fileDescriptor, nil, nil)
                guard clientDescriptor >= 0 else {
                    return
                }
                // The accepted socket would inherit non-blocking mode; its writes are meant to block.
                _ = fcntl(clientDescriptor, F_SETFL, fcntl(clientDescriptor, F_GETFL) & ~O_NONBLOCK)
                continuation.yield(DaemonChannel(fileDescriptor: clientDescriptor))
            }
        }
        acceptSource.setCancelHandler {
            Darwin.close(fileDescriptor)
        }
        acceptSource.resume()
    }

    /// Stops accepting, ends ``connections`` and removes the socket file if it is still this listener's.
    func close() {
        acceptSource.cancel()
        connectionContinuation.finish()
        let path = socketURL.path(percentEncoded: false)
        var status = stat()
        if stat(path, &status) == 0, status.st_ino == boundInode {
            unlink(path)
        }
    }
}

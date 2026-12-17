import Darwin
import Dispatch
import Foundation
import Synchronization

/// One connected Unix-domain stream socket, read and written as lines of JSON.
///
/// Reading happens on a dispatch source as data arrives; ``nextLine()`` and ``waitUntilClosed()`` wait for
/// it without blocking a thread. Writes block until the bytes are handed to the socket, which for the few
/// short lines a request produces is at once. The socket never raises SIGPIPE (`SO_NOSIGPIPE`): writing to
/// a peer that went away throws instead of killing the process.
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

    private let fileDescriptor: Int32
    private let readSource: any DispatchSourceRead
    private let state = Mutex(ReadState())
    private let writeLock = Mutex(())
    private let isClosed = Mutex(false)

    /// Takes over `fileDescriptor`, a connected socket, and closes it when the channel closes.
    init(fileDescriptor: Int32) {
        self.fileDescriptor = fileDescriptor
        var enabled: Int32 = 1
        setsockopt(fileDescriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
        readSource = DispatchSource.makeReadSource(
            fileDescriptor: fileDescriptor, queue: DispatchQueue(label: "com.mxiris.device-use.daemon-channel"))
        readSource.setEventHandler { [weak self] in
            self?.readAvailableBytes()
        }
        readSource.setCancelHandler {
            Darwin.close(fileDescriptor)
        }
        readSource.resume()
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

    /// Writes `message` as one line of JSON.
    func write(_ message: some Encodable & Sendable) throws {
        let line = try DaemonLine.encode(message)
        try writeLock.withLock { _ in
            try line.withUnsafeBytes { bytes in
                var offset = 0
                while offset < bytes.count {
                    let written = Darwin.write(fileDescriptor, bytes.baseAddress! + offset, bytes.count - offset)
                    if written < 0 {
                        if errno == EINTR {
                            continue
                        }
                        throw DaemonError.systemCall("Writing to the background process's socket")
                    }
                    offset += written
                }
            }
        }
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
        readSource.cancel()
        markEnd()
    }

    private func readAvailableBytes() {
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        let count = read(fileDescriptor, &chunk, chunk.count)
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
        guard bindResult == 0, chmod(path, 0o600) == 0, listen(fileDescriptor, 16) == 0, stat(path, &status) == 0 else {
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

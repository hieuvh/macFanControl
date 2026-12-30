import Foundation
import os

/// Serialized coalescing executor for the privileged `smc-helper` CLI.
final class HelperCommandExecutor {
    enum Command {
        case setBatch([(fanId: Int, mode: FanMode, speed: Int?)])
        case reset
    }

    private let queue = DispatchQueue(label: "com.utility.macfancontrol.helper", qos: .userInitiated)
    private let stateLock = NSLock()
    private var isRunning = false
    private var isSyncExecuting = false
    private var activeTask: Process?
    private let activeTaskGroup = DispatchGroup()
    private var pendingCommand: (path: String, command: Command, onComplete: (@Sendable () -> Void)?)?

    func enqueue(path: String, command: Command, onComplete: (@Sendable () -> Void)? = nil) {
        stateLock.lock()
        guard !isSyncExecuting else {
            stateLock.unlock()
            return
        }
        pendingCommand = (path, command, onComplete)
        let shouldStart = !isRunning
        if shouldStart {
            isRunning = true
        }
        stateLock.unlock()

        if shouldStart {
            queue.async { [weak self] in
                self?.drainLoop()
            }
        }
    }

    /// Executes immediately with a bounded timeout (used for safe reset on app quit / system sleep).
    func runSync(path: String, command: Command, timeoutSeconds: TimeInterval = 5.0) {
        let state = PerfLog.signposter.beginInterval("Helper.RunSync")
        defer { PerfLog.signposter.endInterval("Helper.RunSync", state) }

        let deadline = Date().addingTimeInterval(timeoutSeconds)
        stateLock.lock()
        isSyncExecuting = true
        pendingCommand = nil
        let inFlight = activeTask
        stateLock.unlock()

        defer {
            stateLock.lock()
            isSyncExecuting = false
            stateLock.unlock()
        }

        if let inFlight = inFlight {
            if inFlight.isRunning {
                inFlight.terminate()
            }
            let drainTimeout = min(2.0, timeoutSeconds * 0.4)
            if activeTaskGroup.wait(timeout: .now() + drainTimeout) == .timedOut {
                PerfLog.helper.warning("smc-helper in-flight async process did not exit within \(drainTimeout, privacy: .public)s")
            }
        }

        let task = makeTask(path: path, command: command)
        let semaphore = DispatchSemaphore(value: 0)
        task.terminationHandler = { _ in
            semaphore.signal()
        }

        do {
            try task.run()
        } catch {
            PerfLog.helper.error("smc-helper sync execution failed: \(error.localizedDescription, privacy: .public)")
            return
        }

        let remaining = max(timeoutSeconds * 0.6, deadline.timeIntervalSinceNow)
        if semaphore.wait(timeout: .now() + remaining) == .timedOut {
            PerfLog.helper.error("smc-helper sync execution timed out after \(remaining, privacy: .public)s; terminating")
            if task.isRunning {
                task.terminate()
            }
        }
    }

    private func drainLoop() {
        while true {
            stateLock.lock()
            guard !isSyncExecuting, let next = pendingCommand else {
                isRunning = false
                stateLock.unlock()
                return
            }
            pendingCommand = nil
            activeTaskGroup.enter()
            stateLock.unlock()

            let state = PerfLog.signposter.beginInterval("Helper.Execute")
            runProcess(path: next.path, command: next.command)
            PerfLog.signposter.endInterval("Helper.Execute", state)
            activeTaskGroup.leave()
            next.onComplete?()
        }
    }

    private func runProcess(path: String, command: Command) {
        let task = makeTask(path: path, command: command)
        stateLock.lock()
        if isSyncExecuting {
            stateLock.unlock()
            return
        }
        do {
            try task.run()
        } catch {
            stateLock.unlock()
            PerfLog.helper.error("smc-helper execution failed: \(error.localizedDescription, privacy: .public)")
            return
        }
        activeTask = task
        stateLock.unlock()

        defer {
            stateLock.lock()
            if activeTask === task {
                activeTask = nil
            }
            stateLock.unlock()
        }
        task.waitUntilExit()
    }

    private func makeTask(path: String, command: Command) -> Process {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: path)
        // Suppress pipe inheritance / stdout chatter overhead on routine fan speed updates
        task.standardOutput = FileHandle.nullDevice

        switch command {
        case .reset:
            task.arguments = ["reset"]
        case .setBatch(let updates):
            if updates.count == 1, let single = updates.first {
                var args = ["set", "\(single.fanId)", "\(single.mode.rawValue)"]
                if single.mode == .forced, let spd = single.speed {
                    args.append("\(spd)")
                }
                task.arguments = args
            } else {
                var args = ["set-batch"]
                args.reserveCapacity(updates.count + 1)
                for u in updates {
                    if u.mode == .forced, let spd = u.speed {
                        args.append("\(u.fanId):\(u.mode.rawValue):\(spd)")
                    } else {
                        args.append("\(u.fanId):\(u.mode.rawValue)")
                    }
                }
                task.arguments = args
            }
        }

        return task
    }
}

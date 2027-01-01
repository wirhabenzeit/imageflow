import Dispatch

/// Runs blocking work (files, pictures, other programs) away from the main thread and from Swift's own small pool of threads, which has one for each core: work that waits there keeps every other
/// task of the app from running.
///
/// The work is done to its end, also when the task that asked for it is cancelled: `Task.isCancelled` is false in it. Task-local values are there as for whoever asked.
public func offMain<Value: Sendable, Failure: Error>(priority: TaskPriority = .userInitiated, _ work: @escaping @Sendable () throws(Failure) -> Value) async throws(Failure) -> Value {
    try await Task(executorPreference: BlockingThreads.shared, priority: priority) { Result(catching: work) }.value.get()
}

/// The threads of the system's own queues: there are as many as block, up to 64.
private final class BlockingThreads: TaskExecutor {
    static let shared = BlockingThreads()

    func enqueue(_ job: consuming ExecutorJob) {
        let priority = TaskPriority(job.priority) ?? .medium, job = UnownedJob(job), executor = asUnownedTaskExecutor()
        let quality: DispatchQoS.QoSClass = priority >= .high ? .userInitiated : priority >= .medium ? .default : priority >= .low ? .utility : .background
        DispatchQueue.global(qos: quality).async { job.runSynchronously(on: executor) }
    }
}

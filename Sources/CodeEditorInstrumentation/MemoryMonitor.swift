import CodeEditorCommon
import CodeEditorPlatform
import Foundation
#if canImport(Combine)
import Combine
#endif
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Monitors memory usage and provides automatic cleanup capabilities
///
/// MemoryMonitor provides sophisticated memory tracking and automatic cleanup for the code editor.
/// It supports dependency injection for better testability and allows sharing monitors across components.
///
/// ## Overview
///
/// Instead of using the deprecated singleton pattern, create MemoryMonitor instances and inject them
/// through `EditorConfiguration` or directly into components that need memory management.
///
/// ## Basic Usage
///
/// ```swift
/// // Create and configure a monitor
/// let monitor = MemoryMonitor()
/// monitor.memoryThresholdMB = 150.0
/// monitor.enableAutomaticCleanup = true
///
/// // Start monitoring explicitly (since v1.1.0)
/// monitor.startMonitoring()
///
/// // Inject via configuration
/// var config = EditorConfiguration()
/// let setup = EditorSetup(runtimeDependencies: EditorRuntimeDependencies(memoryMonitor: monitor))
/// try editorView.apply(configuration: config)
/// ```
///
/// ## Lifecycle Management
///
/// **Important**: Always stop monitoring when the associated view or component is deallocated:
///
/// ```swift
/// class MyViewController {
///     let monitor = MemoryMonitor()
///     
///     override func viewDidLoad() {
///         super.viewDidLoad()
///         monitor.startMonitoring()
///     }
///     
///     override func viewWillDisappear(_ animated: Bool) {
///         super.viewWillDisappear(animated)
///         monitor.stopMonitoring()
///     }
///     
///     deinit {
///         // Ensure monitoring is stopped if not already done
///         monitor.stopMonitoring()
///     }
/// }
/// ```
///
/// For SwiftUI views:
/// ```swift
/// struct ContentView: View {
///     @StateObject private var monitor = MemoryMonitor()
///     
///     var body: some View {
///         CodeEditor(text: $code)
///             .memoryMonitor(monitor)
///             .onAppear {
///                 monitor.startMonitoring()
///             }
///             .onDisappear {
///                 monitor.stopMonitoring()
///             }
///     }
/// }
/// ```
///
/// ## Integration with CodeEditorView
///
/// When using MemoryMonitor with CodeEditorView, ensure proper cleanup:
///
/// ```swift
/// class CustomEditorView: CodeEditorView {
///     private let memoryMonitor = MemoryMonitor()
///     
///     override func commonInit() {
///         super.commonInit()
///         
///         // Configure memory monitor
///         memoryMonitor.memoryThresholdMB = 200.0
///         memoryMonitor.enableAutomaticCleanup = true
///         
///         // Register cleanup for syntax highlighting cache
///         memoryMonitor.registerCleanupHandler(
///             identifier: "syntax-cache",
///             priority: .medium
///         ) { [weak self] in
///             let freed = self?.syntaxHighlighter?.clearCache() ?? 0
///             return CleanupResult(
///                 success: true,
///                 memoryFreedMB: Double(freed) / 1_048_576,
///                 description: "Cleared syntax highlighting cache"
///             )
///         }
///         
///         memoryMonitor.startMonitoring()
///     }
///     
///     override func removeFromSuperview() {
///         // CRITICAL: Stop monitoring before removal
///         memoryMonitor.stopMonitoring()
///         super.removeFromSuperview()
///     }
/// }
/// ```
///
/// ## Cleanup Handlers
///
/// Register custom cleanup handlers for your resources:
///
/// ```swift
/// monitor.registerCleanupHandler(
///     identifier: "cache-cleanup",
///     priority: .high
/// ) { @MainActor in
///     let freed = MyCache.shared.clear()
///     return CleanupResult(memoryFreedMB: freed)
/// }
/// ```
///
/// ## Multi-Window Applications
///
/// For apps with multiple editor windows, inject a monitor through your app's window manager:
///
/// ```swift
/// @MainActor
/// class EditorWindowManager {
///     let memoryMonitor = MemoryMonitor()
///     
///     func setupMonitor() {
///         memoryMonitor.memoryThresholdMB = 500.0  // Higher for multi-window
///         memoryMonitor.enableAutomaticCleanup = true
///         memoryMonitor.startMonitoring()
///     }
/// }
///
/// class EditorWindowController {
///     let windowManager: EditorWindowManager
///
///     override func windowDidLoad() {
///         super.windowDidLoad()
///         
///         // Register window-specific cleanup
///         windowManager.memoryMonitor.registerCleanupHandler(
///             identifier: "window-\(windowID)",
///             priority: .low
///         ) { [weak self] in
///             guard let self else { return CleanupResult(success: false) }
///             let freed = self.editorView.performCleanup()
///             return CleanupResult(
///                 success: true,
///                 memoryFreedMB: freed,
///                 description: "Cleaned window \(self.windowID)"
///             )
///         }
///     }
///     
///     func windowWillClose(_ notification: Notification) {
///         // Unregister this window's cleanup handler
///         windowManager.memoryMonitor.unregisterCleanupHandler(
///             identifier: "window-\(windowID)"
///         )
///     }
/// }
/// ```
///
/// See `docs/Performance/memory-monitoring.md` for integration examples.
///
@available(macOS 10.15, iOS 13.0, *)
@MainActor
// The conformance is spelled out so that it is declared in this file, not implied
// by the `MemoryMonitoring` extension in another one.
// swiftlint:disable:next redundant_sendable
public final class MemoryMonitor: ObservableObject, Sendable {
    // MARK: - Dependencies

    /// Memory provider for platform-specific memory information
    private let memoryProvider: PlatformMemoryProvider
    // MARK: - Configuration

    /// Memory threshold for triggering cleanup (in MB).
    ///
    /// Compared with the whole process's resident memory
    /// (`mach_task_basic_info.resident_size`), not the editor's own use: in
    /// an app that embeds the editor it measures the host, which is normally
    /// above 100 MB all the time. That is why automatic passes are
    /// edge-triggered and rate-limited (see `minimumAutomaticCleanupInterval`).
    public var memoryThresholdMB: Double = 100.0

    /// Monitoring interval in seconds
    public var monitoringInterval: TimeInterval = 10.0

    /// Enable automatic cleanup when threshold is exceeded
    public var enableAutomaticCleanup: Bool = true

    /// Enable periodic cleanup regardless of memory usage
    public var enablePeriodicCleanup: Bool = true

    /// Periodic cleanup interval in seconds
    public var periodicCleanupInterval: TimeInterval = 300.0 // 5 minutes

    /// The shortest time between two automatic (threshold-driven) passes.
    ///
    /// An automatic pass runs when the footprint first goes above
    /// `memoryThresholdMB`. While it stays above, another runs only once it
    /// has grown by half the threshold since the last pass, or when the
    /// provider's `getMemoryPressure()` is `.critical`, and never sooner than
    /// this interval after the last automatic pass, however the trigger was
    /// re-armed. Falling back below the threshold re-arms the first pass (the
    /// interval still applies). Checking every `monitoringInterval` and
    /// cleaning on every check ran a pass every 10 s in any host above the
    /// threshold.
    ///
    /// `.critical` is not a system memory-pressure event: the monitor has no
    /// system pressure source. `SystemMemoryProvider` reports `.critical`
    /// when this process's resident memory is at least 85 % of physical RAM.
    public var minimumAutomaticCleanupInterval: TimeInterval = 60.0

    // MARK: - State

    /// Current memory usage statistics
    @Published public private(set) var memoryStats = MemoryStatistics()

    /// Registered cleanup handlers
    private var cleanupHandlers: [String: CleanupHandler] = [:]

    /// Memory monitoring task.
    ///
    /// `Task<Void, Never>?` is implicitly `Sendable`, so bare
    /// `nonisolated` storage suffices for `deinit` (which runs in a
    /// nonisolated context) to cancel it. Writes happen only from
    /// `@MainActor` (`startMonitoring` / `stopMonitoring`); the deinit
    /// read happens-after the last `@MainActor` reference is released.
    /// Matches the pattern in `PerformanceObservation.swift`.
    private var monitoringTask: Task<Void, Never>?

    /// Periodic cleanup task. Same isolation discipline as `monitoringTask`.
    private var cleanupTask: Task<Void, Never>?

    /// Logger
    private let logger = CodeEditorLog.logger(category: "MemoryMonitor")

    /// Whether we're under memory pressure
    @Published public private(set) var isUnderPressure: Bool = false

    /// Cleanup operations history
    @Published public private(set) var cleanupHistory: [CleanupOperation] = []

    /// When the last automatic pass ran. Kept through a dip below the
    /// threshold, so the interval holds whatever re-armed the trigger.
    private var lastAutomaticCleanupDate: Date?

    /// The footprint the last automatic pass ran at; `nil` until the
    /// footprint first goes above the threshold, and again once it falls
    /// below (which re-arms the first pass).
    private var lastAutomaticCleanupUsageMB: Double?

    /// The clock the automatic trigger reads; a seam for tests.
    package var now: @MainActor () -> Date = { Date() }

    /// Observer for app termination to ensure cleanup.
    ///
    /// `nonisolated(unsafe)` so `deinit` can pass it to
    /// `NotificationCenter.removeObserver(_:)`. Writes happen only in
    /// `registerForTermination()` (called from the `@MainActor` `init`);
    /// the deinit read happens-after the last reference is released.
    nonisolated(unsafe) private var terminationObserver: NSObjectProtocol?

    // MARK: - Initialization

    /// Initialize with optional memory provider
    /// - Parameter memoryProvider: Platform memory provider (defaults to system provider)
    /// 
    /// - Note: As of v1.1.0, monitoring no longer starts automatically. Call `startMonitoring()` explicitly
    ///   to begin memory monitoring. This change provides better control over resource usage.
    public init(memoryProvider: PlatformMemoryProvider? = nil) {
        self.memoryProvider = memoryProvider ?? SystemMemoryProvider()

        // Note: No longer auto-starts monitoring.
        // Call startMonitoring() explicitly when ready.

        // Register for app termination to ensure cleanup
        registerForTermination()
    }

    deinit {
        // Cancel pending monitoring/cleanup tasks. Without this, the tasks
        // keep their `[weak self]` closures alive in the runtime task queue
        // until their next `Task.sleep` wakes up — visible as zombie work in
        // multi-window or test scenarios where many monitors come and go.
        monitoringTask?.cancel()
        cleanupTask?.cancel()

        // Remove the NotificationCenter observer registered in
        // `registerForTermination()`. The observer block holds only
        // `[weak self]`, so it does not retain the monitor — but the
        // observer entry itself accumulates in NotificationCenter until
        // explicitly removed, which leaks NotificationCenter slots across
        // tests/windows. `removeObserver` is thread-safe.
        if let terminationObserver {
            NotificationCenter.default.removeObserver(terminationObserver)
        }
    }

    /// Register for app termination notifications to ensure cleanup
    private func registerForTermination() {
        #if canImport(AppKit)
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // Cancel tasks directly - they're Optional<Task> so this is safe
            // even from a non-MainActor context during termination
            MainActor.assumeIsolated {
                self?.monitoringTask?.cancel()
                self?.cleanupTask?.cancel()
            }
        }
        #elseif canImport(UIKit)
        terminationObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.monitoringTask?.cancel()
                self?.cleanupTask?.cancel()
            }
        }
        #endif
    }

    // MARK: - Public Methods

    /// Register a cleanup handler.
    ///
    /// - Important: Retain-cycle footgun. The `handler` closure is stored
    ///   strongly inside the monitor for the lifetime of the registration.
    ///   If the closure captures an owner (`self`) by strong reference, the
    ///   owner cannot deinit while the handler is registered — and because
    ///   the typical pattern is "the owner registers in its own init," that
    ///   means the owner *never* deinits.
    ///
    ///   Two requirements every caller must meet:
    ///   1. Capture the owner with `[weak self]` (or `[weak owner]`) — never
    ///      a bare `self.` reference inside the closure.
    ///   2. Unregister via `unregisterCleanupHandler(identifier:)` from the
    ///      owner's teardown path (e.g. `deinit` of a `@MainActor` actor's
    ///      coordinator, or a `removeFromSuperview` override on a view) so
    ///      that the handler entry — and the captured weak reference — go
    ///      away with the owner instead of lingering until the monitor
    ///      itself is released.
    ///
    ///   When the closure has no natural owner (a static cache, a leaf
    ///   service that lives for the process lifetime), captureless form is
    ///   fine; just be explicit about the lifetime in a comment.
    ///
    ///   The class-level docstring example at the top of this file shows
    ///   the canonical `[weak self]` + unregister-in-teardown pattern.
    ///
    /// - Parameters:
    ///   - identifier: Unique identifier for the handler
    ///   - priority: Cleanup priority (higher values are cleaned first)
    ///   - handler: The cleanup handler. **Must capture any owner weakly.**
    public func registerCleanupHandler(
        identifier: String,
        priority: CleanupPriority = .normal,
        handler: @escaping @MainActor @Sendable () async -> CleanupResult
    ) {
        cleanupHandlers[identifier] = CleanupHandler(
            identifier: identifier,
            priority: priority,
            handler: handler
        )

        logger.info("Registered cleanup handler: \(identifier) with priority: \(priority.rawValue)")
    }

    /// Unregister a cleanup handler
    /// - Parameter identifier: The identifier of the handler to remove
    public func unregisterCleanupHandler(identifier: String) {
        cleanupHandlers.removeValue(forKey: identifier)
        logger.info("Unregistered cleanup handler: \(identifier)")
    }

    /// Force immediate cleanup
    /// - Parameter targetReduction: Target memory reduction in MB (nil for all available)
    /// - Returns: Total amount of memory freed
    @discardableResult
    public func performCleanup(targetReduction: Double? = nil) async -> Double {
        let startTime = Date()
        let initialMemory = getCurrentMemoryUsage()

        logger.info("Starting forced cleanup. Initial memory: \(initialMemory)MB")

        var totalFreed: Double = 0
        let sortedHandlers = cleanupHandlers.values.sorted { $0.priority.rawValue > $1.priority.rawValue }

        for handler in sortedHandlers {
            let result = await handler.handler()
            totalFreed += result.memoryFreedMB

            logger.debug("Cleanup handler \(handler.identifier) freed \(result.memoryFreedMB)MB")

            // Check if we've reached the target
            if let target = targetReduction, totalFreed >= target {
                break
            }
        }

        let finalMemory = getCurrentMemoryUsage()
        let actualFreed = max(0, initialMemory - finalMemory)
        let duration = Date().timeIntervalSince(startTime)

        let operation = CleanupOperation(
            timestamp: startTime,
            duration: duration,
            memoryBefore: initialMemory,
            memoryAfter: finalMemory,
            memoryFreed: actualFreed,
            trigger: .manual
        )

        recordCleanupOperation(operation)
        updateMemoryStats()

        logger.info("Cleanup completed. Memory freed: \(actualFreed)MB in \(duration)s")

        return actualFreed
    }

    /// Get current memory usage in MB
    public func getCurrentMemoryUsage() -> Double {
        memoryProvider.getCurrentMemoryUsage()
    }

    /// Get memory pressure status.
    ///
    /// The provider's reading, not a system memory-pressure event. For
    /// `SystemMemoryProvider` it is this process's resident memory as a share
    /// of physical RAM: `.warning` from 60 %, `.urgent` from 75 %,
    /// `.critical` from 85 %.
    public func getMemoryPressure() -> MemoryPressure {
        memoryProvider.getMemoryPressure()
    }

    /// Start memory monitoring
    /// 
    /// - Note: Since v1.1.0, monitoring must be started explicitly. This provides better control
    ///   over when resource-intensive monitoring begins.
    public func startMonitoring() {
        stopMonitoring()

        // Start monitoring task
        monitoringTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }

                await self.checkMemoryUsage()

                do {
                    try await Task.sleep(for: .seconds(self.monitoringInterval))
                } catch {
                    // Task was cancelled
                    return
                }
            }
        }

        // Start periodic cleanup task if enabled
        if enablePeriodicCleanup {
            cleanupTask = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }

                    do {
                        try await Task.sleep(for: .seconds(self.periodicCleanupInterval))
                    } catch {
                        // Task was cancelled
                        return
                    }

                    await self.performPeriodicCleanup()
                }
            }
        }

        logger.info("Memory monitoring started")
    }

    /// Stop memory monitoring
    public func stopMonitoring() {
        monitoringTask?.cancel()
        monitoringTask = nil

        cleanupTask?.cancel()
        cleanupTask = nil

        logger.info("Memory monitoring stopped")
    }

    /// Get memory statistics
    public func getMemoryStatistics() -> MemoryStatistics {
        var stats = memoryStats
        stats.currentUsageMB = getCurrentMemoryUsage()
        return stats
    }

    /// Reset statistics
    public func resetStatistics() {
        memoryStats = MemoryStatistics()
        cleanupHistory.removeAll()
        logger.info("Memory statistics reset")
    }

    /// Sets peak memory back to current usage and clears the usage history.
    /// Triggers `@Published` notification for `memoryStats` observers.
    public func resetPeak() {
        memoryStats.peakUsageMB = memoryStats.currentUsageMB
        memoryStats.usageHistory.removeAll(keepingCapacity: true)
    }

    /// Runs one threshold check now, as the monitoring loop does every
    /// `monitoringInterval`: the seam tests drive the automatic trigger by.
    package func checkMemoryUsageNow() async {
        await checkMemoryUsage()
    }

    // MARK: - Private Methods

    private func checkMemoryUsage() async {
        let currentUsage = getCurrentMemoryUsage()
        updateMemoryStats(currentUsage: currentUsage)

        // Update pressure status
        let wasUnderPressure = isUnderPressure
        isUnderPressure = memoryProvider.isUnderMemoryPressure()

        // Notify if pressure status changed
        if isUnderPressure != wasUnderPressure {
            logger.info("Memory pressure changed: \(wasUnderPressure ? "normal" : "pressure") -> \(isUnderPressure ? "pressure" : "normal")")
        }

        guard currentUsage > memoryThresholdMB else {
            lastAutomaticCleanupUsageMB = nil
            return
        }
        if enableAutomaticCleanup && shouldRunAutomaticCleanup(atUsage: currentUsage) {
            logger.warning("Memory usage (\(currentUsage)MB) exceeded threshold (\(self.memoryThresholdMB)MB)")

            lastAutomaticCleanupDate = now()
            lastAutomaticCleanupUsageMB = currentUsage
            let targetReduction = currentUsage - (self.memoryThresholdMB * 0.8) // Target 80% of threshold
            await performAutomaticCleanup(targetReduction: targetReduction)
        }
    }

    /// See `minimumAutomaticCleanupInterval`.
    private func shouldRunAutomaticCleanup(atUsage usage: Double) -> Bool {
        if let lastDate = lastAutomaticCleanupDate,
           now().timeIntervalSince(lastDate) < minimumAutomaticCleanupInterval {
            return false
        }
        guard let lastUsage = lastAutomaticCleanupUsageMB else { return true }
        return usage >= lastUsage + memoryThresholdMB * 0.5
            || memoryProvider.getMemoryPressure() == .critical
    }

    private func performAutomaticCleanup(targetReduction: Double) async {
        let freed = await performCleanup(targetReduction: targetReduction)

        _ = CleanupOperation(
            timestamp: Date(),
            duration: 0, // Will be updated by performCleanup
            memoryBefore: 0, // Will be updated by performCleanup
            memoryAfter: 0, // Will be updated by performCleanup
            memoryFreed: freed,
            trigger: .automatic
        )

        logger.info("Automatic cleanup freed \(freed)MB")
    }

    private func performPeriodicCleanup() async {
        let freed = await performCleanup()

        _ = CleanupOperation(
            timestamp: Date(),
            duration: 0,
            memoryBefore: 0,
            memoryAfter: 0,
            memoryFreed: freed,
            trigger: .periodic
        )

        logger.info("Periodic cleanup freed \(freed)MB")
    }

    private func updateMemoryStats(currentUsage: Double? = nil) {
        let usage = currentUsage ?? getCurrentMemoryUsage()

        memoryStats.currentUsageMB = usage
        memoryStats.peakUsageMB = max(memoryStats.peakUsageMB, usage)
        memoryStats.lastUpdateTime = Date()

        // Update rolling average
        memoryStats.usageHistory.append(usage)
        if memoryStats.usageHistory.count > 100 { // Keep last 100 readings
            memoryStats.usageHistory.removeFirst()
        }

        memoryStats.averageUsageMB = memoryStats.usageHistory.reduce(0, +) / Double(memoryStats.usageHistory.count)
    }

    private func recordCleanupOperation(_ operation: CleanupOperation) {
        cleanupHistory.append(operation)

        // Keep only last 50 cleanup operations
        if cleanupHistory.count > 50 {
            cleanupHistory.removeFirst()
        }

        // Update statistics
        memoryStats.totalCleanupOperations += 1
        memoryStats.totalMemoryFreed += operation.memoryFreed
    }
}

/// Represents a cleanup handler
private struct CleanupHandler {
    let identifier: String
    let priority: CleanupPriority
    let handler: @MainActor @Sendable () async -> CleanupResult
}

/// Priority levels for cleanup operations
public enum CleanupPriority: Int, CaseIterable, Sendable {
    case low = 0
    case normal = 1
    case high = 2
    case critical = 3
}

/// Result of a cleanup operation
public struct CleanupResult: Sendable {
    public let memoryFreedMB: Double
    public let description: String?

    public init(memoryFreedMB: Double, description: String? = nil) {
        self.memoryFreedMB = memoryFreedMB
        self.description = description
    }
}

/// Cleanup operation trigger
public enum CleanupTrigger: String, Sendable {
    case manual
    case automatic
    case periodic
}

/// Record of a cleanup operation
public struct CleanupOperation: Sendable, Identifiable {
    public let id = UUID()
    public let timestamp: Date
    public let duration: TimeInterval
    public let memoryBefore: Double
    public let memoryAfter: Double
    public let memoryFreed: Double
    public let trigger: CleanupTrigger
}

/// Memory usage statistics
@MainActor
public struct MemoryStatistics {
    /// Current memory usage in megabytes.
    public var currentUsageMB: Double = 0
    /// Peak memory usage in megabytes.
    public var peakUsageMB: Double = 0
    /// Average memory usage in megabytes.
    public var averageUsageMB: Double = 0
    /// Total number of cleanup operations performed.
    public var totalCleanupOperations: Int = 0
    /// Total amount of memory freed in megabytes.
    public var totalMemoryFreed: Double = 0
    /// Timestamp of the last statistics update.
    public var lastUpdateTime = Date()

    /// History of memory usage measurements.
    public var usageHistory: [Double] = []

    /// Memory efficiency metric (0-1, higher is better).
    public var memoryEfficiency: Double {
        guard peakUsageMB > 0 else { return 0 }
        return 1.0 - (averageUsageMB / peakUsageMB)
    }

    /// Average memory freed per cleanup operation.
    public var cleanupEffectiveness: Double {
        guard totalCleanupOperations > 0 else { return 0 }
        return totalMemoryFreed / Double(totalCleanupOperations)
    }

    /// Creates a zero-initialized `MemoryStatistics`. Useful for tests and previews.
    public init() {}
}

// MARK: - Extensions

extension MemoryMonitor {
    /// Convenience initializer for testing with mock provider
    public static func mock(
        memoryUsage: Double = 100.0,
        memoryPressure: MemoryPressure = .normal
    ) -> MemoryMonitor {
        let mockProvider = MockMemoryProvider(
            memoryUsage: memoryUsage,
            memoryPressure: memoryPressure
        )
        return MemoryMonitor(memoryProvider: mockProvider)
    }

    /// Test helper: returns a `MemoryMonitor` with the given fixed `memoryStats` values.
    /// Use for snapshot tests and coordinator tests that need specific peak/current values.
    public static func mock(
        currentUsageMB: Double,
        peakUsageMB: Double,
        averageUsageMB: Double = 0,
        usageHistory: [Double] = [],
        isUnderPressure: Bool = false
    ) -> MemoryMonitor {
        let monitor = Self.mock(
            memoryUsage: currentUsageMB,
            memoryPressure: isUnderPressure ? .critical : .normal
        )
        monitor.memoryStats.currentUsageMB = currentUsageMB
        monitor.memoryStats.peakUsageMB = peakUsageMB
        monitor.memoryStats.averageUsageMB = averageUsageMB == 0 ? currentUsageMB : averageUsageMB
        monitor.memoryStats.usageHistory = usageHistory
        return monitor
    }
}

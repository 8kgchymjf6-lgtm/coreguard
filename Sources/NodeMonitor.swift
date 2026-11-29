import Foundation
import SwiftUI

@MainActor
final class NodeMonitor: ObservableObject {
    enum NotificationTestStatus: String {
        case sending = "Sending test notification…"
        case accepted = "macOS accepted the test notification."
        case denied = "Allow CoreGuard in System Settings → Notifications."
        case failed = "macOS could not schedule the test notification."
    }

    @Published private(set) var notificationTestStatus: NotificationTestStatus?
    @Published var connected = false
    @Published var warnings: [String] = []
    @Published var blockHeight = 0
    @Published var headers: Int?
    @Published private(set) var initialBlockDownload: Bool?
    @Published var syncProgress = 0.0
    @Published var lastBlockTime: Date?
    @Published var isSyncStalled = false
    @Published var peers: Int?
    @Published var inboundPeers: Int?
    @Published var outboundPeers: Int?
    @Published var networkActive: Bool?
    @Published var chain: String?
    @Published var coreVersion: String?
    @Published var pruned: Bool?
    @Published var pruneHeight: Int?
    @Published var pruneTargetSizeBytes: Int?
    @Published var chainSizeOnDiskBytes: Int?
    @Published var onionReachable: Bool?
    @Published var onionProxy: String?
    @Published var socksProxyReady: Bool?
    @Published var torControlStatus: CoreGuardTorControlStatus = .notConfigured
    @Published private(set) var torBootstrapProgress: Int?
    @Published private(set) var torCircuitEstablished: Bool?
    @Published var peerSummary: CoreGuardPeerSummary?
    @Published var mempoolTransactions: Int?
    @Published var mempoolSizeMB: Double?
    @Published var networkBytesReceived: Int?
    @Published var networkBytesSent: Int?
    @Published private(set) var history: [CoreGuardHistorySample]
    @Published private(set) var notificationHistory: [CoreGuardNotificationHistoryEntry]
    @Published private(set) var unassignedNotificationHistory: [CoreGuardNotificationHistoryEntry]
    @Published var connectionIssue: String?
    @Published private(set) var isRefreshing = false
    @Published private(set) var isTestingTor = false
    @Published private(set) var lastTorTest: CoreGuardSnapshot?
    @Published private(set) var lastTorTestDate: Date?

    var canTestTor: Bool { collector != nil }
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var lastSuccessfulUpdate: Date?
    @Published private(set) var retryDelaySeconds: Int?
    var onSnapshot: (() -> Void)?

    var formattedBlockHeight: String {
        connected || blockHeight > 0
            ? blockHeight.formatted(.number.locale(.current))
            : "—"
    }

    func menuBarValue(for display: CoreGuardMenuBarDisplay) -> String {
        display.value(
            connected: connected, blockHeight: blockHeight, syncProgress: syncProgress,
            isSynced: isSynced,
            peers: peers,
            torPeers: peerSummary?.confirmedTorPeers,
            proxyPeers: peerSummary?.proxyRoutedPeers,
            outboundPeers: peerSummary?.total,
            mempoolTransactions: mempoolTransactions
        )
    }

    var headerLag: Int? {
        guard let headers else { return nil }
        return max(0, headers - blockHeight)
    }

    var isSynced: Bool {
        connected && headerLag != nil && headerLag == 0
            && (initialBlockDownload.map { !$0 } ?? (syncProgress >= 0.9999))
    }

    var isSyncUnverified: Bool {
        Self.syncRequiresVerification(
            isSynced: isSynced, peers: peers, networkActive: networkActive)
    }

    static func syncRequiresVerification(
        isSynced: Bool, peers: Int?, networkActive: Bool?
    ) -> Bool {
        isSynced && (networkActive == false || (peers.map { $0 <= 0 } ?? true))
    }

    var syncHealthLabel: String {
        guard connected else { return CoreGuardStrings.localized("Waiting for node") }
        if isSyncStalled { return CoreGuardStrings.localized("Sync appears stalled") }
        if isSyncUnverified {
            return CoreGuardStrings.localized("Sync unverified")
        }
        return isSynced
            ? CoreGuardStrings.localized("Synced")
            : CoreGuardStrings.localized("Syncing")
    }

    var torPeerSharePercent: Int? {
        guard let torPeers = peerSummary?.peersOnActiveTorCircuits,
            let outboundPeers, outboundPeers > 0
        else { return nil }
        return min(100, torPeers * 100 / outboundPeers)
    }

    var torControlStatusLabel: String {
        CoreGuardStrings.localized(torControlStatus.localizationKey)
    }

    var diagnosticReport: String {
        let timestamp = lastUpdated?.formatted(date: .abbreviated, time: .shortened) ?? "—"
        let lines = [
            "CoreGuard diagnostic summary",
            "macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "Bitcoin Core: \(connected ? "connected" : (connectionIssue ?? "unavailable"))",
            "Chain: \(chain ?? "unknown") · block \(blockHeight) · sync \(syncProgress.formatted(.percent.precision(.fractionLength(1))))",
            "Headers behind: \(headerLag.map(String.init) ?? "unknown") · sync stalled: \(isSyncStalled ? "yes" : "no")",
            "Peers: \(peers.map(String.init) ?? "unknown") · outbound Tor peers: \(peerSummary?.peersOnActiveTorCircuits.map(String.init) ?? "unknown")",
            "Network active: \(networkActive.map(String.init(describing:)) ?? "unknown")",
            "Tor control: \(String(describing: torControlStatus))",
            "Tor bootstrap: \(torBootstrapProgress.map(String.init) ?? "unknown")",
            "Tor circuit established: \(torCircuitEstablished.map(String.init(describing:)) ?? "unknown")",
            "Updated: \(timestamp)",
        ]
        return lines.joined(separator: "\n")
    }

    var connectionStatusLabel: String {
        if connected {
            return CoreGuardStrings.localized(operationalWarnings.isEmpty ? "ONLINE" : "WARNINGS")
        }
        if isRefreshing && lastUpdated == nil { return CoreGuardStrings.localized("Connecting…") }
        return CoreGuardStrings.localized("Disconnected")
    }

    var connectionStatusHelp: String {
        guard connected else {
            return CoreGuardStrings.localized(connectionIssue ?? "Bitcoin Core is unavailable")
        }
        return operationalWarnings.isEmpty
            ? CoreGuardStrings.localized("Bitcoin Core is connected")
            : operationalWarnings.joined(separator: "\n")
    }

    var operationalWarnings: [String] {
        var messages = warnings
        if isSyncStalled {
            messages.append(
                CoreGuardStrings.localized("Bitcoin Core synchronization appears stalled"))
        }
        if peers == 0 {
            messages.append(CoreGuardStrings.localized("No Bitcoin peers are connected"))
        }
        if networkActive == false {
            messages.append(CoreGuardStrings.localized("Bitcoin Core networking is inactive"))
        }
        if onionReachable == false {
            messages.append(CoreGuardStrings.localized("Bitcoin Core reports Onion unreachable"))
        }
        return Array(Set(messages)).sorted()
    }

    private var collector: CoreGuardDataCollector?
    private var refreshTask: Task<Void, Never>?
    private var generation = 0
    private let makeRPC: (CoreGuardConfiguration) -> BitcoinCoreRPC
    private let notificationSender: CoreGuardNotificationSender
    private var refreshTimer: Timer?
    private var manualRefreshQueued = false
    private var forcedRefreshQueued = false
    private var consecutiveFailures = 0
    private var nextRetryDate: Date?
    private let defaults: UserDefaults
    private var notificationHistoryStore: CoreGuardNotificationHistoryStore
    private var unassignedNotificationHistoryStore: CoreGuardNotificationHistoryStore
    private var alertTracker = CoreGuardAlertTracker()
    private var historyStore: CoreGuardHistoryStore
    private var lastSyncProgressAt: Date?
    private var alertDelivery = CoreGuardAlertDelivery()

    init(
        notificationSender: CoreGuardNotificationSender? = nil,
        defaults: UserDefaults = .standard,
        makeRPC: @escaping (CoreGuardConfiguration) -> BitcoinCoreRPC = { $0.bitcoinRPC }
    ) {
        self.notificationSender = notificationSender ?? CoreGuardNotificationSender()
        self.makeRPC = makeRPC
        self.defaults = defaults
        let profileID = CoreGuardNodeProfileStore.load(from: defaults).selectedID
        historyStore = CoreGuardHistoryStore(profileID: profileID, defaults: defaults)
        history = historyStore.samples
        notificationHistoryStore = CoreGuardNotificationHistoryStore(
            profileID: profileID, defaults: defaults)
        notificationHistory = notificationHistoryStore.entries
        unassignedNotificationHistoryStore = .unassigned(defaults: defaults)
        unassignedNotificationHistory = unassignedNotificationHistoryStore.entries
    }

    func startMonitoring() {
        guard refreshTimer == nil else { return }
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh(bypassBackoff: false) }
        }
        timer.tolerance = 1
        refreshTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        refresh()
    }

    func stopMonitoring() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        cancelRefresh()
    }

    private func cancelRefresh() {
        generation += 1
        refreshTask?.cancel()
        refreshTask = nil
        collector?.stopMonitoring()
        isRefreshing = false
        isTestingTor = false
        lastTorTest = nil
        lastTorTestDate = nil
        manualRefreshQueued = false
        forcedRefreshQueued = false
    }

    func refresh(forceTorCheck: Bool = false, bypassBackoff: Bool = true) {
        guard let collector else { return }
        if !bypassBackoff, let nextRetryDate, Date.now < nextRetryDate { return }
        if forceTorCheck {
            isTestingTor = true
            lastTorTest = nil
            lastTorTestDate = nil
        }
        guard refreshTask == nil else {
            manualRefreshQueued = manualRefreshQueued || bypassBackoff
            forcedRefreshQueued = forcedRefreshQueued || forceTorCheck
            return
        }
        isRefreshing = true
        let generation = self.generation
        refreshTask = Task.detached(priority: .utility) { [weak self] in
            let snapshot = await collector.collect(forceTorCheck: forceTorCheck)
            guard !Task.isCancelled else { return }
            await self?.apply(
                snapshot, generation: generation, completedTorTest: forceTorCheck)
        }
    }

    func configure(_ configuration: CoreGuardConfiguration?, profileID: UUID) {
        cancelRefresh()
        collector = configuration.map {
            CoreGuardDataCollector(
                rpc: makeRPC($0),
                expectedNetwork: $0.network,
                torControlSettings: CoreGuardTorControlSettings(
                    host: "127.0.0.1", port: $0.torControlPort, cookieFilePath: $0.torCookiePath
                )
            )
        }
        historyStore = CoreGuardHistoryStore(profileID: profileID, defaults: defaults)
        history = historyStore.samples
        notificationHistoryStore = CoreGuardNotificationHistoryStore(
            profileID: profileID, defaults: defaults)
        notificationHistory = notificationHistoryStore.entries
        alertTracker = CoreGuardAlertTracker()
        alertDelivery = CoreGuardAlertDelivery()
        consecutiveFailures = 0
        nextRetryDate = nil
        retryDelaySeconds = nil
        connected = false
        blockHeight = 0
        syncProgress = 0
        warnings = []
        connectionIssue = nil
        lastUpdated = nil
        lastSuccessfulUpdate = nil
        clearConnectionDetails()
        refresh()
        onSnapshot?()
    }

    private func apply(
        _ snapshot: CoreGuardSnapshot, generation: Int, completedTorTest: Bool
    ) {
        guard self.generation == generation else { return }
        refreshTask = nil
        isRefreshing = false
        if completedTorTest {
            lastTorTest = snapshot
            lastTorTestDate = .now
        }
        isTestingTor = forcedRefreshQueued
        lastUpdated = .now
        if snapshot.connected {
            lastSuccessfulUpdate = lastUpdated
            consecutiveFailures = 0
            nextRetryDate = nil
            retryDelaySeconds = nil
        } else {
            consecutiveFailures += 1
            let delay = CoreGuardRetryPolicy.delaySeconds(
                afterConsecutiveFailures: consecutiveFailures)
            retryDelaySeconds = delay
            nextRetryDate = .now.addingTimeInterval(TimeInterval(delay))
        }
        connected = snapshot.connected
        connectionIssue = snapshot.connectionIssue
        warnings = snapshot.warnings
        if snapshot.connected {
            let progressed =
                snapshot.blockHeight.map { $0 > blockHeight } == true
                || snapshot.headers.map { $0 > (headers ?? 0) } == true
                || snapshot.syncProgress.map { $0 > syncProgress + 0.00001 } == true
            if progressed || lastSyncProgressAt == nil { lastSyncProgressAt = .now }
            if let height = snapshot.blockHeight { blockHeight = height }
            headers = snapshot.headers
            initialBlockDownload = snapshot.initialBlockDownload
            if let progress = snapshot.syncProgress { syncProgress = progress }
            lastBlockTime = snapshot.lastBlockTime
            networkBytesReceived = snapshot.networkBytesReceived
            networkBytesSent = snapshot.networkBytesSent
            peers = snapshot.peers
            inboundPeers = snapshot.inboundPeers
            outboundPeers = snapshot.outboundPeers
            networkActive = snapshot.networkActive
            chain = snapshot.chain
            coreVersion = snapshot.coreVersion
            pruned = snapshot.pruned
            pruneHeight = snapshot.pruneHeight
            pruneTargetSizeBytes = snapshot.pruneTargetSizeBytes
            chainSizeOnDiskBytes = snapshot.chainSizeOnDiskBytes
            onionReachable = snapshot.onionReachable
            onionProxy = snapshot.onionProxy
            socksProxyReady = snapshot.socksProxyReady
            torControlStatus = snapshot.torControlStatus
            torBootstrapProgress = snapshot.torBootstrapProgress
            torCircuitEstablished = snapshot.torCircuitEstablished
            peerSummary = snapshot.peerSummary
            mempoolTransactions = snapshot.mempoolTransactions
            mempoolSizeMB = snapshot.mempoolSizeMB
            let preferences = CoreGuardNotificationPreferences.load(from: defaults)
            isSyncStalled =
                !isSynced
                && Date.now.timeIntervalSince(lastSyncProgressAt ?? .now)
                    >= TimeInterval(preferences.syncStallMinutes * 60)
        } else {
            clearConnectionDetails()
        }
        if connected { recordHistorySample() }
        updateAlerts()
        onSnapshot?()

        if manualRefreshQueued {
            let forceTorCheck = forcedRefreshQueued
            manualRefreshQueued = false
            forcedRefreshQueued = false
            refresh(forceTorCheck: forceTorCheck)
        }
    }

    private func clearConnectionDetails() {
        headers = nil
        lastBlockTime = nil
        isSyncStalled = false
        lastSyncProgressAt = nil
        peers = nil
        inboundPeers = nil
        outboundPeers = nil
        networkActive = nil
        chain = nil
        coreVersion = nil
        pruned = nil
        pruneHeight = nil
        pruneTargetSizeBytes = nil
        chainSizeOnDiskBytes = nil
        onionReachable = nil
        onionProxy = nil
        socksProxyReady = nil
        torControlStatus = .notConfigured
        torBootstrapProgress = nil
        torCircuitEstablished = nil
        peerSummary = nil
        mempoolTransactions = nil
        mempoolSizeMB = nil
        networkBytesReceived = nil
        networkBytesSent = nil

        initialBlockDownload = nil
    }

    private func updateAlerts() {
        let now = Date.now
        let preferences = CoreGuardNotificationPreferences.load(from: defaults)
        let alerts = alertTracker.newlyActiveAlerts(
            connected: connected,
            peers: peers,
            networkActive: networkActive,
            onionReachable: onionReachable,
            warnings: warnings,
            syncStalled: isSyncStalled,
            minimumPeers: preferences.peerWarningsEnabled ? preferences.peerWarningThreshold : 0,
            minimumTorPercent: preferences.minimumTorPercent,
            torPeers: peerSummary?.peersOnActiveTorCircuits,
            outboundPeers: outboundPeers
        )
        if !alerts.isEmpty {
            let messages = alerts.map { $0.message(connectionIssue: connectionIssue) }.sorted()
            notificationHistoryStore.append(messages, date: now)
            notificationHistory = notificationHistoryStore.entries
        }

        let ready = alertDelivery.readyToSend(
            newlyActive: alerts, active: alertTracker.activeAlerts,
            preferences: preferences, at: now
        )
        for message in ready.map({ $0.message() }).sorted() {
            notificationSender.send(message)
        }
        if let deadline = alertDelivery.outageDeadline, deadline > now,
            let nextRetryDate, nextRetryDate > deadline
        {
            self.nextRetryDate = deadline
            retryDelaySeconds = Int(ceil(deadline.timeIntervalSince(now)))
        }
    }

    private func recordHistorySample() {
        let sample = CoreGuardHistorySample(
            date: .now,
            height: blockHeight,
            syncProgress: syncProgress,
            peers: peers,
            torPeers: peerSummary?.confirmedTorPeers,
            bytesReceived: networkBytesReceived,
            bytesSent: networkBytesSent
        )
        if historyStore.record(sample) { history = historyStore.samples }
    }

    func sendTestNotification() {
        guard notificationTestStatus != .sending else { return }
        notificationTestStatus = .sending
        notificationSender.send(CoreGuardStrings.localized("This is a test from CoreGuard.")) {
            [weak self] result in
            self?.notificationTestStatus =
                switch result {
                case .accepted: .accepted
                case .denied: .denied
                case .failed: .failed
                }
        }
    }

    func clearNotificationHistory() {
        notificationHistoryStore.clear()
        notificationHistory = notificationHistoryStore.entries
    }

    func clearUnassignedNotificationHistory() {
        unassignedNotificationHistoryStore.clear()
        unassignedNotificationHistory = unassignedNotificationHistoryStore.entries
    }

    func clearHistory() {
        historyStore.clear()
        history = []
    }
}

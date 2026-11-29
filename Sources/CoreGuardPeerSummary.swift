import Foundation

struct CoreGuardPeerSummary: Sendable, Equatable {
    let total: Int
    let proxyRoutedPeers: Int
    let confirmedTorPeers: Int?
    let peersAwaitingAttribution: Int

    var peersOnActiveTorCircuits: Int? {
        peersAwaitingAttribution == 0 ? confirmedTorPeers : nil
    }

    static func make(
        peers: [[String: Any]]?,
        torStreams: [CoreGuardTorStream]?,
        proxyByNetwork: [String: String],
        torProxy: String?
    ) -> CoreGuardPeerSummary? {
        guard let peers else { return nil }
        let outboundPeers = peers.filter { ($0["inbound"] as? Bool) == false }
        let torRoutedPeers = outboundPeers.filter { peer in
            guard let network = peer["network"] as? String,
                let torProxy,
                !torProxy.isEmpty
            else { return false }
            return proxyByNetwork[network] == torProxy
        }
        guard let torStreams else {
            return CoreGuardPeerSummary(
                total: outboundPeers.count,
                proxyRoutedPeers: torRoutedPeers.count,
                confirmedTorPeers: nil,
                peersAwaitingAttribution: torRoutedPeers.count
            )
        }

        let activeStreamsByTarget = Dictionary(
            grouping: torStreams.filter(\.hasActiveCircuit), by: \.target)
        let peerKeys = torRoutedPeers.compactMap { peer -> String? in
            guard let address = peer["addr"] as? String,
                let bindAddress = peer["addrbind"] as? String,
                let normalizedBind = CoreGuardTorPeerInspector.normalizedEndpoint(bindAddress)
            else { return nil }
            return "\(address)|\(normalizedBind)"
        }
        let peerKeyCounts = Dictionary(grouping: peerKeys, by: { $0 }).mapValues(\.count)
        var matchedPeerKeys: Set<String> = []

        for peer in torRoutedPeers {
            guard let address = peer["addr"] as? String, !address.isEmpty else { continue }
            let targetStreams = activeStreamsByTarget[address] ?? []
            guard !targetStreams.isEmpty else { continue }

            guard let bindAddress = peer["addrbind"] as? String,
                let normalizedBind = CoreGuardTorPeerInspector.normalizedEndpoint(bindAddress)
            else {
                continue
            }

            let matchingStreams = targetStreams.filter { stream in
                guard let sourceAddress = stream.sourceAddress,
                    let normalizedSource = CoreGuardTorPeerInspector.normalizedEndpoint(
                        sourceAddress)
                else { return false }
                return normalizedSource == normalizedBind
            }

            let peerKey = "\(address)|\(normalizedBind)"
            let hasUnattributedTargetStream = targetStreams.contains {
                $0.sourceAddress == nil
            }
            if matchingStreams.count == 1,
                peerKeyCounts[peerKey] == 1,
                !hasUnattributedTargetStream
            {
                matchedPeerKeys.insert(peerKey)
            }
        }

        let confirmedTorPeers = matchedPeerKeys.count
        return CoreGuardPeerSummary(
            total: outboundPeers.count,
            proxyRoutedPeers: torRoutedPeers.count,
            confirmedTorPeers: confirmedTorPeers,
            peersAwaitingAttribution: torRoutedPeers.count - confirmedTorPeers
        )
    }
}

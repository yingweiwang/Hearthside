//
// LocalNetworkService.swift
// bitchat
//
// Same-Wi-Fi transport. Bonjour advertises only a fingerprint prefix under
// `_hearthside._tcp` (no group id, no nickname, empty TXT). A peer is trusted
// after they sign a fresh challenge with the Ed25519 key already pinned in a
// group roster. Group envelopes stay group-encrypted. Large files use the
// LAN frames directly and skip the 1 MB Blossom cap.
//
// This is free and unencumbered software released into the public domain.
// For more information, see <https://unlicense.org>
//

import BitFoundation
import BitLogger
import Foundation
import HearthsideArchive
#if canImport(Network)
import Network
#endif

@MainActor
final class LocalNetworkService {
    static let shared = LocalNetworkService()
    static let serviceType = "_hearthside._tcp"
    static let maxFileBytes = 32 * 1024 * 1024

    private var groups: @MainActor () -> [BitchatGroup] = { [] }
    private var identity: @MainActor () -> LANLocalIdentity? = { nil }
    private var onEnvelope: @MainActor (Data) -> Void = { _ in }
    private var onFile: @MainActor (_ fingerprint: String, _ header: LANFileHeader, _ bytes: Data) -> Void = { _, _, _ in }
    private var started = false
    private var instanceName = ""
    private var links: [Link] = []

    #if canImport(Network)
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var parameters: NWParameters {
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true
        parameters.allowLocalEndpointReuse = true
        return parameters
    }
    #endif

    func configure(
        groups: @escaping @MainActor () -> [BitchatGroup],
        identity: @escaping @MainActor () -> LANLocalIdentity?,
        onEnvelope: @escaping @MainActor (Data) -> Void,
        onFile: @escaping @MainActor (_ fingerprint: String, _ header: LANFileHeader, _ bytes: Data) -> Void
    ) {
        self.groups = groups
        self.identity = identity
        self.onEnvelope = onEnvelope
        self.onFile = onFile
        refreshMembers()
    }

    func start() {
        guard !TestEnvironment.isRunningTests else { return }
        guard let local = identity(), local.noisePublicKey.count == 32 else { return }
        let name = String(LANFrameCodec.fingerprint(forNoisePublicKey: local.noisePublicKey).prefix(16))
        guard !name.isEmpty else { return }
        instanceName = name
        #if canImport(Network)
        guard listener == nil else {
            refreshMembers()
            return
        }
        do {
            let listener = try NWListener(using: parameters)
            listener.service = NWListener.Service(name: name, type: Self.serviceType)
            listener.newConnectionHandler = { [weak self] connection in
                MainActor.assumeIsolated {
                    self?.accept(connection)
                }
            }
            listener.stateUpdateHandler = { state in
                if case .failed(let error) = state {
                    SecureLogger.error("LAN listener failed: \(error)", category: .session)
                }
            }
            listener.start(queue: .main)
            self.listener = listener

            let browser = NWBrowser(for: .bonjour(type: Self.serviceType, domain: nil), using: parameters)
            browser.browseResultsChangedHandler = { [weak self] results, _ in
                let endpoints = results.map(\.endpoint)
                MainActor.assumeIsolated {
                    self?.connect(to: endpoints)
                }
            }
            browser.start(queue: .main)
            self.browser = browser
            started = true
        } catch {
            SecureLogger.error("LAN listener could not start: \(error)", category: .session)
        }
        #endif
    }

    func stop() {
        #if canImport(Network)
        listener?.cancel()
        listener = nil
        browser?.cancel()
        browser = nil
        #endif
        for link in links {
            link.cancel()
        }
        links.removeAll()
        started = false
    }

    func refreshMembers() {
        let members = rosterMembers()
        for link in links {
            link.session.replaceMembers(members)
        }
    }

    func covers(group: BitchatGroup, excluding myFingerprint: String) -> Bool {
        let others = group.members.filter { $0.fingerprint.lowercased() != myFingerprint.lowercased() }
        guard !others.isEmpty else { return false }
        let online = Set(links.compactMap(\.fingerprint))
        return others.allSatisfy { online.contains($0.fingerprint.lowercased()) }
    }

    func fileCap(for peerID: PeerID) -> Int {
        guard peerID.isGroup, let group = group(for: peerID) else { return FamilyDocumentPolicy.maxBytes }
        let mine = identity().map { LANFrameCodec.fingerprint(forNoisePublicKey: $0.noisePublicKey) } ?? ""
        let others = group.members.filter { $0.fingerprint.lowercased() != mine.lowercased() }
        let online = Set(links.compactMap(\.fingerprint))
        let reachable = others.contains { online.contains($0.fingerprint.lowercased()) }
        return reachable ? Self.maxFileBytes : FamilyDocumentPolicy.maxBytes
    }

    func sendGroupEnvelope(_ payload: Data) {
        guard let envelope = GroupMessageEnvelope.decode(payload),
              let group = groups().first(where: { $0.groupID == envelope.groupID }),
              let frame = LANFrameCodec.encode(.groupEnvelope(payload)) else { return }
        let allowed = Set(group.members.map { $0.fingerprint.lowercased() })
        for link in links where link.session.isAuthenticated {
            guard let fingerprint = link.fingerprint, allowed.contains(fingerprint) else { continue }
            link.send(frame)
        }
    }

    @discardableResult
    func sendGroupFile(to peerID: PeerID, messageID: String, fileName: String, mimeType: String, bytes: Data) -> Bool {
        guard peerID.isGroup,
              let group = group(for: peerID),
              bytes.count <= Self.maxFileBytes,
              group.groupID.count == 16 else { return false }
        let mine = identity().map { LANFrameCodec.fingerprint(forNoisePublicKey: $0.noisePublicKey) } ?? ""
        let allowed = Set(group.members.map { $0.fingerprint.lowercased() }.filter { $0 != mine.lowercased() })
        let targets = links.filter { link in
            guard link.session.isAuthenticated, let fingerprint = link.fingerprint else { return false }
            return allowed.contains(fingerprint)
        }
        guard !targets.isEmpty else { return false }
        let transferID = UUID().uuidString
        let safeName = String(fileName.prefix(80))
        let header = LANFileHeader(
            transferID: transferID,
            messageID: String(messageID.prefix(80)),
            groupID: group.groupID,
            fileName: safeName,
            mimeType: String(mimeType.prefix(80)),
            totalBytes: UInt32(bytes.count)
        )
        guard let headerFrame = LANFrameCodec.encode(.fileHeader(header)) else { return false }
        var frames = [headerFrame]
        var offset = 0
        var index: UInt32 = 0
        while offset < bytes.count {
            let end = min(offset + 64 * 1024, bytes.count)
            guard let chunk = LANFrameCodec.encode(.fileChunk(
                id: transferID,
                index: index,
                bytes: bytes.subdata(in: offset..<end)
            )) else { return false }
            frames.append(chunk)
            offset = end
            index += 1
        }
        for link in targets {
            for frame in frames {
                link.send(frame)
            }
        }
        return true
    }

    func myFingerprint() -> String {
        guard let key = identity()?.noisePublicKey, key.count == 32 else { return "" }
        return LANFrameCodec.fingerprint(forNoisePublicKey: key)
    }

    func group(for peerID: PeerID) -> BitchatGroup? {
        guard peerID.isGroup else { return nil }
        return groups().first { $0.peerID == peerID }
    }

    private func rosterMembers() -> [LANMemberKey] {
        let mine = identity().map { LANFrameCodec.fingerprint(forNoisePublicKey: $0.noisePublicKey) } ?? ""
        var seen = Set<String>()
        var members: [LANMemberKey] = []
        for group in groups() {
            for member in group.members {
                let fingerprint = member.fingerprint.lowercased()
                guard fingerprint != mine.lowercased(), seen.insert(fingerprint).inserted, member.signingKey.count == 32 else { continue }
                members.append(LANMemberKey(fingerprint: fingerprint, signingPublicKey: member.signingKey))
            }
        }
        return members
    }

    #if canImport(Network)
    private func accept(_ connection: NWConnection) {
        guard let local = identity() else {
            connection.cancel()
            return
        }
        let link = Link(connection: connection, session: LANSession(local: local, members: rosterMembers()))
        links.append(link)
        connection.stateUpdateHandler = { [weak self, weak link] state in
            MainActor.assumeIsolated {
                guard let self, let link else { return }
                if case .ready = state {
                    for event in link.session.start() {
                        self.apply(event, link: link)
                    }
                    self.receive(link)
                } else if case .failed = state {
                    self.remove(link)
                } else if case .cancelled = state {
                    self.remove(link)
                }
            }
        }
        connection.start(queue: .main)
    }

    private func connect(to endpoints: [NWEndpoint]) {
        guard !instanceName.isEmpty, let local = identity() else { return }
        for endpoint in endpoints {
            guard case .service(let name, _, _, _) = endpoint else { continue }
            let remote = name.lowercased()
            guard remote < instanceName.lowercased() else { continue }
            guard !links.contains(where: { $0.endpointKey == remote }) else { continue }
            let connection = NWConnection(to: endpoint, using: parameters)
            let link = Link(connection: connection, session: LANSession(local: local, members: rosterMembers()))
            link.endpointKey = remote
            links.append(link)
            connection.stateUpdateHandler = { [weak self, weak link] state in
                MainActor.assumeIsolated {
                    guard let self, let link else { return }
                    if case .ready = state {
                        for event in link.session.start() {
                            self.apply(event, link: link)
                        }
                        self.receive(link)
                    } else if case .failed = state {
                        self.remove(link)
                    } else if case .cancelled = state {
                        self.remove(link)
                    }
                }
            }
            connection.start(queue: .main)
        }
    }

    private func receive(_ link: Link) {
        link.connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self, weak link] data, _, isComplete, error in
            let chunk = data
            MainActor.assumeIsolated {
                guard let self, let link, self.links.contains(where: { $0 === link }) else { return }
                self.refreshMembers()
                if let chunk {
                    for frame in link.decoder.append(chunk) {
                        for event in link.session.receive(frame) {
                            self.apply(event, link: link)
                        }
                    }
                }
                if isComplete || error != nil || !self.links.contains(where: { $0 === link }) {
                    self.remove(link)
                    return
                }
                self.receive(link)
            }
        }
    }
    #endif

    private func apply(_ event: LANSessionEvent, link: Link) {
        switch event {
        case .send(let data):
            link.send(data)
        case .authenticated(let fingerprint):
            let key = fingerprint.lowercased()
            if links.contains(where: { $0 !== link && $0.fingerprint == key }) {
                remove(link)
                return
            }
            link.fingerprint = key
        case .groupEnvelope(let payload):
            guard link.session.isAuthenticated else { return }
            onEnvelope(payload)
        case .fileHeader(let header):
            guard link.session.isAuthenticated, header.totalBytes > 0, Int(header.totalBytes) <= Self.maxFileBytes else { return }
            link.incoming[header.transferID] = IncomingFile(header: header)
        case .fileChunk(let id, let index, let bytes):
            guard var file = link.incoming[id], Int(index) < 512, file.chunks[index] == nil else { return }
            file.received += bytes.count
            guard file.received <= Int(file.header.totalBytes) else {
                link.incoming.removeValue(forKey: id)
                return
            }
            file.chunks[index] = bytes
            let indexes = file.chunks.keys.sorted()
            if file.received == Int(file.header.totalBytes),
               indexes == Array(UInt32(0)..<UInt32(indexes.count)),
               let fingerprint = link.fingerprint {
                var assembled = Data()
                for part in indexes {
                    if let chunk = file.chunks[part] { assembled.append(chunk) }
                }
                link.incoming.removeValue(forKey: id)
                if assembled.count == Int(file.header.totalBytes) {
                    onFile(fingerprint, file.header, assembled)
                }
            } else {
                link.incoming[id] = file
            }
        case .failed:
            remove(link)
        }
    }

    private func remove(_ link: Link) {
        link.cancel()
        links.removeAll { $0 === link }
    }
}

#if canImport(Network)
@MainActor
private final class Link {
    let connection: NWConnection
    let session: LANSession
    var decoder = LANStreamDecoder()
    var fingerprint: String?
    var endpointKey = ""
    var incoming: [String: IncomingFile] = [:]

    init(connection: NWConnection, session: LANSession) {
        self.connection = connection
        self.session = session
    }

    func send(_ data: Data) {
        connection.send(content: data, completion: .contentProcessed { _ in })
    }

    func cancel() {
        connection.cancel()
    }
}
#endif

private struct IncomingFile {
    var header: LANFileHeader
    var chunks: [UInt32: Data] = [:]
    var received = 0
}

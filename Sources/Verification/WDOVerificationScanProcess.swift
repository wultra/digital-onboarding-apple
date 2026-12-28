//
// Copyright 2023 Wultra s.r.o.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
// http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions
// and limitations under the License.
//

import UIKit

/// Describes the state of documents that need to be uploaded to the server.
public class WDOVerificationScanProcess {

    /// All documents that need to be scanned.
    public let documents: [WDOScannedDocument]

    /// Which document should be scanned next. `nil` when all documents are uploaded and accepted (or awaiting processing).
    public var nextDocumentToScan: WDOScannedDocument? {
        documents.first { $0.sides.isEmpty || $0.uploadState == .rejected }
    }

    // internal init
    internal init(types: [WDODocumentType]) {
        self.documents = types.map { .init($0) }
    }

    // fileprivate init for restoring from v2 cache with pre-populated documents
    fileprivate init(restoredDocuments: [WDOScannedDocument]) {
        self.documents = restoredDocuments
    }
}

/// Document that needs to be scanned during process.
public class WDOScannedDocument {

    /// Type of the document.
    public let type: WDODocumentType

    /// Upload state.
    public var uploadState: UploadState {
        // if there are no sides, consider the document not uploaded
        guard !sides.isEmpty else {
            return .notUploaded
        }
        // if any side is rejected, consider whole document rejected
        if sides.contains(where: { $0.uploadState == .rejected }) {
            return .rejected
        }
        return sides.allSatisfy({ $0.uploadState == .accepted }) ? .accepted : .notUploaded
    }

    /// Sides of the document that were uploaded on the server.
    public private(set) var sides: [Side]

    fileprivate init(_ type: WDODocumentType, sides: [Side] = []) {
        self.type = type
        self.sides = sides
    }

    fileprivate func processServerData(documents: [Document]) {
        sides = documents.map { doc in
            let state: UploadState = switch doc.action {
            case .error: .rejected
            case .proceed: .accepted
            case .wait: .notUploaded
            }
            return .init(type: .from(apiType: doc.side), serverId: doc.id, uploadState: state)
        }
    }

    /// State of the document on the server.
    public enum UploadState {

        /// The document has no uploaded sides yet, or the server is still processing them.
        case notUploaded

        /// The document was accepted by the server.
        case accepted

        /// The document was rejected and needs to be re-uploaded.
        case rejected
    }

    /// Side of the uploaded document.
    public struct Side {

        /// Type of the side.
        public let type: WDODocumentSide

        /// ID on the server. Use this ID when reuploading.
        public let serverId: String

        /// Upload state of the document
        public let uploadState: UploadState
    }
}

// MARK: - Internal/Private

extension WDOVerificationScanProcess {

    convenience init?(cacheData: String) {
        // Try v2 JSON format first
        if let jsonData = cacheData.data(using: .utf8),
            let cache = try? JSONDecoder().decode(CacheV2.self, from: jsonData),
            cache.v == 2 {
            let docs = cache.documents.map { cachedDoc in
                WDOScannedDocument(
                    cachedDoc.type,
                    sides: cachedDoc.sides.map { cachedSide in
                        WDOScannedDocument.Side(
                            type: cachedSide.side == .front ? .front : .back,
                            serverId: cachedSide.serverId,
                            uploadState: cachedSide.uploadState.asPublic
                        )
                    }
                )
            }
            self.init(restoredDocuments: docs)
            return
        }

        // Fall back to v1 format
        let split = cacheData.split(separator: ":").map { String($0) }
        guard split.count == 2 else {
            D.error("Cannot create scan process from cache - unknown cache format")
            return nil
        }

        guard let version = CacheVersion(rawValue: split[0]), version == .v1 else {
            D.error("Cannot create scan process from cache - unknown cache version")
            return nil
        }

        let types = split[1].split(separator: ",").compactMap(String.init)
        self.init(types: types)
    }

    @discardableResult
    func feed(_ serverData: [Document]) -> [Document] {
        let latest = serverData.latestPerTypeAndSide()
        for group in Dictionary(grouping: latest, by: { $0.type }) {
            if let document = documents.first(where: { $0.type == group.key }) {
                document.processServerData(documents: group.value)
            }
        }
        return latest
    }

    private enum CacheVersion: String {
        case v1
    }

    enum CacheError: Error {
        case encodingFailed
    }

    // Cache v2 format: JSON with document types, sides, and server IDs.
    // Allows auto-assigning originalDocumentId on resubmit.
    private struct CacheV2: Codable {
        let v: Int
        let documents: [CachedDocument]

        struct CachedDocument: Codable {
            let type: String
            let sides: [CachedSide]
        }

        struct CachedSide: Codable {
            let side: Side
            let serverId: String
            let uploadState: UploadState

            enum Side: String, Codable {
                case front
                case back
            }

            enum UploadState: String, Codable {
                case accepted
                case rejected
                case notUploaded

                var asPublic: WDOScannedDocument.UploadState {
                    switch self {
                    case .accepted: return .accepted
                    case .rejected: return .rejected
                    case .notUploaded: return .notUploaded
                    }
                }

                static func from(_ state: WDOScannedDocument.UploadState) -> Self {
                    switch state {
                    case .accepted: return .accepted
                    case .rejected: return .rejected
                    case .notUploaded: return .notUploaded
                    }
                }
            }
        }
    }

    func dataForCache() throws -> String {
        let cache = CacheV2(
            v: 2,
            documents: documents.map { doc in
                CacheV2.CachedDocument(
                    type: doc.type,
                    sides: doc.sides.map { side in
                        CacheV2.CachedSide(
                            side: side.type == .front ? .front : .back,
                            serverId: side.serverId,
                            uploadState: .from(side.uploadState)
                        )
                    }
                )
            }
        )
        let data = try JSONEncoder().encode(cache)
        guard let string = String(data: data, encoding: .utf8) else {
            throw WDOVerificationScanProcess.CacheError.encodingFailed
        }
        return string
    }

    // MARK: - Keychain Cache

    /// Keychain key scoped to `processId` so cached scan progress is isolated per verification process.
    private static func keychainKey(for processId: String) -> String { "wdocp_\(processId)" }

    /// Loads a previously persisted scan process for `processId` from Keychain.
    static func loadFromCache(for processId: String) -> WDOVerificationScanProcess? {
        guard let data = KeychainWrapper.standard.string(forKey: keychainKey(for: processId)) else {
            return nil
        }
        return WDOVerificationScanProcess(cacheData: data)
    }

    /// Persists this scan process to Keychain under `processId`.
    func saveToCache(for processId: String) {
        if let cacheData = try? dataForCache() {
            KeychainWrapper.standard.set(cacheData, forKey: Self.keychainKey(for: processId))
        } else {
            D.error("Failed to encode cache v2 - process will not be cached")
        }
    }

    /// Removes any cached scan process for `processId` from Keychain.
    static func clearCache(for processId: String) {
        KeychainWrapper.standard.removeObject(forKey: keychainKey(for: processId))
    }
}

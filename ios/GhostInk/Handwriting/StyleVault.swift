import CryptoKit
import Foundation
import Security
import SwiftData

/// Seals handwriting styles with AES-GCM. The key lives in the keychain and is synchronised through
/// iCloud Keychain (end-to-end encrypted), so a style can be opened on the user's other iPads but by no one else.
enum StyleVault {
    enum VaultError: LocalizedError {
        case keychain(OSStatus)
        case corrupt

        var errorDescription: String? {
            switch self {
            case .keychain(let status): "Couldn't reach the keychain (\(status))."
            case .corrupt: "This handwriting style couldn't be opened on this iPad. Turn on iCloud Keychain or retake the handwriting test here."
            }
        }
    }

    private static let service = "app.ghostink.style-key"
    private static let account = "v1"

    static func seal(_ style: HandwritingStyle) throws -> Data {
        try seal(style, using: key())
    }

    static func open(_ data: Data) throws -> HandwritingStyle {
        try open(data, using: key())
    }

    static func seal(_ style: HandwritingStyle, using key: SymmetricKey) throws -> Data {
        let json = try JSONEncoder().encode(style)
        let compressed = try (json as NSData).compressed(using: .lzfse) as Data
        let box = try AES.GCM.seal(compressed, using: key)
        guard let combined = box.combined else { throw VaultError.corrupt }
        return combined
    }

    static func open(_ data: Data, using key: SymmetricKey) throws -> HandwritingStyle {
        let box = try AES.GCM.SealedBox(combined: data)
        let compressed = try AES.GCM.open(box, using: key)
        let json = try (compressed as NSData).decompressed(using: .lzfse) as Data
        return try JSONDecoder().decode(HandwritingStyle.self, from: json)
    }

    private static func key() throws -> SymmetricKey {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess, let data = item as? Data {
            return SymmetricKey(data: data)
        }
        guard status == errSecItemNotFound else { throw VaultError.keychain(status) }

        let newKey = SymmetricKey(size: .bits256)
        let keyData = newKey.withUnsafeBytes { Data($0) }
        let add: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: true,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
            kSecValueData as String: keyData,
        ]
        var addStatus = SecItemAdd(add as CFDictionary, nil)
        if addStatus != errSecSuccess {
            // iCloud Keychain can be unavailable (e.g. some simulators); fall back to a device-only key.
            var local = add
            local[kSecAttrSynchronizable as String] = false
            local[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            addStatus = SecItemAdd(local as CFDictionary, nil)
        }
        guard addStatus == errSecSuccess else { throw VaultError.keychain(addStatus) }
        return newKey
    }
}

/// Loads and caches decrypted styles for the Font Book, editor and companion writer.
@MainActor
final class StyleStore: ObservableObject {
    static let shared = StyleStore()

    private var cache: [UUID: (updated: Date, style: HandwritingStyle)] = [:]
    @Published private(set) var lastError: String?

    func style(for record: HandwritingStyleRecord) -> HandwritingStyle? {
        if let cached = cache[record.id], cached.updated == record.updatedAt { return cached.style }
        guard !record.sealedPayload.isEmpty else { return nil }
        do {
            let style = try StyleVault.open(record.sealedPayload)
            cache[record.id] = (record.updatedAt, style)
            return style
        } catch {
            lastError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return nil
        }
    }

    func save(_ style: HandwritingStyle, to record: HandwritingStyleRecord) throws {
        record.sealedPayload = try StyleVault.seal(style)
        record.sampleCount = style.sampleCount
        record.coverage = style.coverage
        record.updatedAt = Date()
        cache[record.id] = (record.updatedAt, style)
    }

    func forget(_ record: HandwritingStyleRecord) {
        cache[record.id] = nil
    }

    /// The record a notebook should write with: its own choice, else the default, else any style.
    func record(for notebook: Notebook?, in context: ModelContext) -> HandwritingStyleRecord? {
        let all = (try? context.fetch(FetchDescriptor<HandwritingStyleRecord>(sortBy: [SortDescriptor(\.createdAt)]))) ?? []
        if let id = notebook?.styleID, let chosen = all.first(where: { $0.id == id }) { return chosen }
        return all.first(where: \.isDefault) ?? all.first
    }

    func synthesizer(for notebook: Notebook?, in context: ModelContext) -> HandwritingSynthesizer? {
        guard let record = record(for: notebook, in: context), let style = style(for: record) else { return nil }
        return HandwritingSynthesizer(style: style)
    }
}

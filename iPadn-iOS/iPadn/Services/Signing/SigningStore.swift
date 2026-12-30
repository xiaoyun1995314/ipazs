import ZsignSwift
import Foundation
import Security
import CryptoKit

struct SigningCertificate: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var displayName: String
    var originalFileName: String
    var fileName: String
    var commonName: String
    var teamID: String
    var expiresAt: Date?
    var serialNumber: String?
    var fingerprint: String?
    var issuer: String?
    var subject: String?
    var notBefore: Date?
    var importedAt: Date
}

struct ProfileCertificate: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var commonName: String
    var teamID: String
    var serialNumber: String?
    var fingerprint: String?
    var issuer: String?
    var subject: String
    var notBefore: Date?
    var notAfter: Date?
}

struct SigningProfile: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var displayName: String
    var originalFileName: String
    var fileName: String
    var applicationIdentifier: String
    var bundleIDPattern: String
    var teamID: String
    var teamName: String
    var expiresAt: Date?
    var deviceCount: Int
    var isEnterprise: Bool
    var provisionsAllDevices: Bool?
    var provisionedDevices: [String]?
    var platforms: [String]
    var certificates: [ProfileCertificate]?
    var entitlementsData: Data?
    var entitlementKeys: [String]?
    var entitlementDescriptions: [String: String]?
    var profileUUID: String? = nil
    var importedAt: Date

    var isWildcard: Bool { bundleIDPattern.contains("*") }

    func covers(bundleID: String) -> Bool {
        let pattern = bundleIDPattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pattern.isEmpty else { return false }
        if pattern == "*" { return true }
        if pattern.hasSuffix("*") {
            return bundleID.hasPrefix(String(pattern.dropLast()))
        }
        return pattern == bundleID
    }
}

enum SigningStoreError: LocalizedError {
    case badPassword
    case invalidCertificate
    case invalidProfile
    case emptyFile
    case fileWriteFailed
    case keychainUnavailable
    case certificateAlreadyExists
    case profileAlreadyExists

    var errorDescription: String? {
        switch self {
        case .badPassword: return "p12 密码错误或证书无效"
        case .invalidCertificate: return "证书解析失败，请检查 p12 文件"
        case .invalidProfile: return "描述文件解析失败，请检查 mobileprovision"
        case .emptyFile: return "文件为空"
        case .fileWriteFailed: return "文件写入失败"
        case .keychainUnavailable: return "系统钥匙串暂时不可用，证书未导入，请稍后重试"
        case .certificateAlreadyExists: return "证书已存在，无需重复导入"
        case .profileAlreadyExists: return "描述文件已存在，无需重复导入"
        }
    }
}

private enum SigningKeychain {
    private static let service = "com.xinyun.app.signing"

    static func set(_ password: String, account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        var attributes = query
        attributes[kSecValueData as String] = Data(password.utf8)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    static func password(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else { return nil }
        return value
    }

    static func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

@MainActor
final class SigningStore: ObservableObject {
    static let shared = SigningStore()

    @Published private(set) var certificates: [SigningCertificate] = []
    @Published private(set) var profiles: [SigningProfile] = []
    @Published var selectedCertificateID: UUID?
    @Published var selectedProfileID: UUID?

    private let rootURL: URL
    private let certificatesDirectory: URL
    private let profilesDirectory: URL
    private let secretsDirectory: URL
    let importedIPADirectory: URL
    let injectionDirectory: URL
    let signedOutputDirectory: URL

    private let selectedCertificateKey = "signing_selected_certificate"
    private let selectedProfileKey = "signing_selected_profile"

    private init() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let applicationSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        rootURL = documents.appendingPathComponent("Signing", isDirectory: true)
        certificatesDirectory = rootURL.appendingPathComponent("Certificates", isDirectory: true)
        profilesDirectory = rootURL.appendingPathComponent("Profiles", isDirectory: true)
        secretsDirectory = applicationSupport
            .appendingPathComponent("Signing", isDirectory: true)
            .appendingPathComponent("Secrets", isDirectory: true)
        importedIPADirectory = rootURL.appendingPathComponent("IPAs", isDirectory: true)
        injectionDirectory = rootURL.appendingPathComponent("Injections", isDirectory: true)
        signedOutputDirectory = rootURL.appendingPathComponent("Signed", isDirectory: true)

        for directory in [rootURL, certificatesDirectory, profilesDirectory, secretsDirectory, importedIPADirectory, injectionDirectory, signedOutputDirectory] {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        let legacySecrets = documents.appendingPathComponent("Signing/Secrets", isDirectory: true)
        if let items = try? FileManager.default.contentsOfDirectory(at: legacySecrets, includingPropertiesForKeys: nil) {
            for item in items {
                let target = secretsDirectory.appendingPathComponent(item.lastPathComponent)
                if FileManager.default.fileExists(atPath: target.path) {
                    try? FileManager.default.removeItem(at: item)
                } else {
                    try? FileManager.default.moveItem(at: item, to: target)
                }
                try? FileManager.default.setAttributes([FileAttributeKey(rawValue: "NSFileProtection"): FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: target.path)
            }
            try? FileManager.default.removeItem(at: legacySecrets)
        }

        load()
    }

    var selectedCertificate: SigningCertificate? {
        certificates.first(where: { $0.id == selectedCertificateID })
    }

    var selectedProfile: SigningProfile? {
        profiles.first(where: { $0.id == selectedProfileID })
    }

    func certificateURL(for certificate: SigningCertificate) -> URL {
        certificatesDirectory.appendingPathComponent(certificate.fileName)
    }

    func profileURL(for profile: SigningProfile) -> URL {
        profilesDirectory.appendingPathComponent(profile.fileName)
    }

    func password(for certificate: SigningCertificate) -> String? {
        let account = certificate.id.uuidString
        if let value = SigningKeychain.password(account: account) {
            return value
        }

        // One-time migration for older versions that stored the p12 password
        // in a protected plaintext file. Keep the old file unless Keychain
        // confirms the migration, so a temporary Keychain failure loses nothing.
        let legacyFile = secretsDirectory.appendingPathComponent("\(account).txt")
        guard let legacyPassword = try? String(contentsOf: legacyFile, encoding: .utf8),
              SigningKeychain.set(legacyPassword, account: account) else { return nil }
        try? FileManager.default.removeItem(at: legacyFile)
        return legacyPassword
    }

    func importCertificate(data: Data, originalFileName: String, password: String, displayName: String) async throws -> SigningCertificate {
        guard !data.isEmpty else { throw SigningStoreError.emptyFile }
        let metadata = try await Task.detached(priority: .userInitiated) {
            try SigningParser.certificate(data: data, password: password)
        }.value
        if let fingerprint = metadata.fingerprint?.replacingOccurrences(of: ":", with: "").uppercased(),
           !fingerprint.isEmpty,
           certificates.contains(where: { $0.fingerprint?.replacingOccurrences(of: ":", with: "").uppercased() == fingerprint }) {
            throw SigningStoreError.certificateAlreadyExists
        }
        let fallbackName = (originalFileName as NSString).deletingPathExtension
        let resolvedCommonName = metadata.commonName.isEmpty ? fallbackName : metadata.commonName
        let id = UUID()
        let fileName = "\(id.uuidString).p12"
        let destination = certificatesDirectory.appendingPathComponent(fileName)
        do {
            try data.write(to: destination, options: .atomic)
        } catch {
            throw SigningStoreError.fileWriteFailed
        }

        let certificate = SigningCertificate(
            id: id,
            displayName: displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? resolvedCommonName : displayName,
            originalFileName: originalFileName,
            fileName: fileName,
            commonName: resolvedCommonName,
            teamID: metadata.teamID,
            expiresAt: metadata.expiresAt,
            serialNumber: metadata.serialNumber,
            fingerprint: metadata.fingerprint,
            issuer: metadata.issuer,
            subject: metadata.subject,
            notBefore: metadata.notBefore,
            importedAt: Date()
        )
        guard SigningKeychain.set(password, account: id.uuidString) else {
            // Never create a new plaintext password fallback. Remove the p12
            // copy too, because it is unusable without its securely stored key.
            try? FileManager.default.removeItem(at: destination)
            throw SigningStoreError.keychainUnavailable
        }
        certificates.append(certificate)
        selectedCertificateID = id
        pairProfileToCertificate()
        save()
        return certificate
    }

    func importProfile(data: Data, originalFileName: String) async throws -> SigningProfile {
        guard !data.isEmpty else { throw SigningStoreError.emptyFile }
        let metadata = try await Task.detached(priority: .userInitiated) {
            try SigningParser.profile(data: data)
        }.value
        if let profileUUID = metadata.uuid?.lowercased(),
           profiles.contains(where: { $0.profileUUID?.lowercased() == profileUUID }) {
            throw SigningStoreError.profileAlreadyExists
        }
        if metadata.uuid == nil {
            let digest = SHA256.hash(data: data).map { String(format: "%02X", $0) }.joined()
            let isDuplicate = profiles.contains { profile in
                guard let existing = try? Data(contentsOf: profileURL(for: profile)) else { return false }
                return SHA256.hash(data: existing).map { String(format: "%02X", $0) }.joined() == digest
            }
            if isDuplicate { throw SigningStoreError.profileAlreadyExists }
        }
        let id = UUID()
        let fileName = "\(id.uuidString).mobileprovision"
        let destination = profilesDirectory.appendingPathComponent(fileName)
        do {
            try data.write(to: destination, options: .atomic)
        } catch {
            throw SigningStoreError.fileWriteFailed
        }

        let profile = SigningProfile(
            id: id,
            displayName: metadata.name,
            originalFileName: originalFileName,
            fileName: fileName,
            applicationIdentifier: metadata.applicationIdentifier,
            bundleIDPattern: metadata.bundleIDPattern,
            teamID: metadata.teamID,
            teamName: metadata.teamName,
            expiresAt: metadata.expiresAt,
            deviceCount: metadata.deviceCount,
            isEnterprise: metadata.isEnterprise,
            provisionsAllDevices: metadata.provisionsAllDevices,
            provisionedDevices: metadata.provisionedDevices,
            platforms: metadata.platforms,
            certificates: metadata.certificates,
            entitlementsData: metadata.entitlementsData,
            entitlementKeys: metadata.entitlementKeys,
            entitlementDescriptions: metadata.entitlementDescriptions,
            profileUUID: metadata.uuid,
            importedAt: Date()
        )
        profiles.append(profile)
        selectedProfileID = id
        pairCertificateToProfile()
        save()
        return profile
    }

    func importIPABackground(from source: URL) async throws -> URL {
        let fileName = source.lastPathComponent.isEmpty ? UUID().uuidString + ".ipa" : source.lastPathComponent
        let destination = importedIPADirectory.appendingPathComponent("\(UUID().uuidString)-\(fileName)")
        let needsScope = source.startAccessingSecurityScopedResource()
        return try await Task.detached(priority: .utility) {
            defer { if needsScope { source.stopAccessingSecurityScopedResource() } }
            do {
                try FileManager.default.copyItem(at: source, to: destination)
                return destination
            } catch {
                throw SigningStoreError.fileWriteFailed
            }
        }.value
    }

    func importIPA(from source: URL) throws -> URL {
        let fileName = source.lastPathComponent.isEmpty ? UUID().uuidString + ".ipa" : source.lastPathComponent
        let destination = importedIPADirectory.appendingPathComponent("\(UUID().uuidString)-\(fileName)")
        let needsScope = source.startAccessingSecurityScopedResource()
        defer { if needsScope { source.stopAccessingSecurityScopedResource() } }
        do {
            try FileManager.default.copyItem(at: source, to: destination)
        } catch {
            throw SigningStoreError.fileWriteFailed
        }
        return destination
    }


    /// 本地自适应选择：证书不按 IPA 原始 Bundle ID 匹配。
    /// 选取当前可用证书及其可配对的描述文件，并将该描述文件提供给主程序和所有扩展；
    /// 不因 IPA 原始标识与描述文件 App ID 不同而在签名前拒绝任务。
    /// 本地自适应选择：证书不与 IPA 原始 Bundle ID 做相等比较。
    /// 只校验证书与描述文件的真实授权关系，并为主程序及每个扩展分别选择
    /// 能覆盖该组件 Bundle ID 的描述文件（精确 App ID 或 wildcard）。
    func bestSigningMatch(for bundleIDs: [String]) -> (
        certificate: SigningCertificate,
        password: String,
        profiles: [String: SigningProfile]
    )? {
        var identifiers: [String] = []
        for value in bundleIDs {
            let id = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !id.isEmpty && !identifiers.contains(id) { identifiers.append(id) }
        }
        guard !identifiers.isEmpty else { return nil }

        let now = Date()
        let orderedCertificates = certificates.sorted { left, right in
            if left.id == selectedCertificateID { return true }
            if right.id == selectedCertificateID { return false }
            return (left.expiresAt ?? .distantFuture) > (right.expiresAt ?? .distantFuture)
        }

        for certificate in orderedCertificates {
            if let expiry = certificate.expiresAt, expiry <= now { continue }
            if let start = certificate.notBefore, start > now { continue }
            guard let certificatePassword = password(for: certificate) else { continue }

            var selectedProfiles: [String: SigningProfile] = [:]
            var allComponentsAuthorized = true

            for identifier in identifiers {
                let candidates = profiles.filter { profile in
                    (profile.expiresAt == nil || profile.expiresAt! > now)
                        && profileAuthorizesCertificate(profile, certificate: certificate)
                }.sorted { left, right in
                    // 先优先精确规则和更具体的授权规则，不能让“当前选中”覆盖更合适的组件描述文件。
                    if isBetterProfile(left, than: right, for: identifier) { return true }
                    if isBetterProfile(right, than: left, for: identifier) { return false }
                    if left.id == selectedProfileID { return true }
                    if right.id == selectedProfileID { return false }
                    if left.isEnterprise != right.isEnterprise { return left.isEnterprise }
                    return left.id.uuidString < right.id.uuidString
                }

                guard let profile = candidates.first else {
                    allComponentsAuthorized = false
                    break
                }
                selectedProfiles[identifier] = profile
            }

            guard allComponentsAuthorized, selectedProfiles.count == identifiers.count else {
                continue
            }
            return (certificate, certificatePassword, selectedProfiles)
        }
        return nil
    }

    /// 为签名页和更新页统一生成原始组件 ID 到第三方签名 ID 的映射。
    /// 所有查找键始终保留 IPA 内的原始 Bundle ID，避免签名阶段无法定位对应描述文件。
    func mappedBundleIdentifiers(
        for matchedProfiles: [String: SigningProfile],
        primaryBundleID: String,
        primaryBundleIDOverride: String = ""
    ) -> [String: String] {
        guard let primaryProfile = matchedProfiles[primaryBundleID] else { return [:] }

        // Generate deterministic identifiers from the IPA's original Bundle ID.
        // This keeps repeat signing/updates stable while preventing unrelated apps
        // signed with the same exact third-party App ID from installing over each other.
        func stableSuffix(for originalID: String) -> String {
            let digest = SHA256.hash(data: Data(originalID.utf8))
            return digest.prefix(6).map { String(format: "%02X", $0) }.joined().lowercased()
        }

        var result: [String: String] = [:]
        let primaryPattern = primaryProfile.bundleIDPattern.trimmingCharacters(in: .whitespacesAndNewlines)
        let primaryMappedID: String
        if primaryPattern.hasSuffix("*") {
            let prefix = String(primaryPattern.dropLast())
            primaryMappedID = originalIDHasPrefix(primaryBundleID, prefix: prefix)
                ? primaryBundleID
                : prefix + primaryBundleID.replacingOccurrences(of: ".", with: "-")
        } else if !primaryPattern.isEmpty {
            primaryMappedID = primaryPattern + "." + stableSuffix(for: primaryBundleID)
        } else {
            primaryMappedID = primaryBundleID
        }

        for (originalID, profile) in matchedProfiles {
            let pattern = profile.bundleIDPattern.trimmingCharacters(in: .whitespacesAndNewlines)
            let mappedID: String
            if originalID == primaryBundleID {
                mappedID = primaryMappedID
            } else if pattern.hasSuffix("*") {
                let prefix = String(pattern.dropLast())
                mappedID = originalID.hasPrefix(prefix)
                    ? originalID
                    : prefix + originalID.replacingOccurrences(of: ".", with: "-")
            } else if !pattern.isEmpty && profile.id == primaryProfile.id,
                      originalID.hasPrefix(primaryBundleID + ".") {
                let relative = String(originalID.dropFirst(primaryBundleID.count + 1))
                mappedID = primaryMappedID + "." + relative
            } else if !pattern.isEmpty {
                mappedID = pattern + "." + stableSuffix(for: originalID)
            } else {
                mappedID = originalID
            }
            result[originalID] = mappedID
        }

        let override = primaryBundleIDOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        if !override.isEmpty {
            result[primaryBundleID] = override
        }
        return result
    }

    private func originalIDHasPrefix(_ originalID: String, prefix: String) -> Bool {
        originalID.hasPrefix(prefix)
    }

    private func isBetterProfile(
        _ candidate: SigningProfile,
        than current: SigningProfile,
        for bundleID: String
    ) -> Bool {
        let candidateExact = candidate.bundleIDPattern == bundleID
        let currentExact = current.bundleIDPattern == bundleID
        if candidateExact != currentExact { return candidateExact }
        if candidate.bundleIDPattern.count != current.bundleIDPattern.count {
            return candidate.bundleIDPattern.count > current.bundleIDPattern.count
        }
        return (candidate.expiresAt ?? .distantFuture) > (current.expiresAt ?? .distantFuture)
    }

    /// 描述文件必须属于同一 Team，并且其 DeveloperCertificates（如有）
    /// 必须实际包含当前 p12 证书。
    private func profileAuthorizesCertificate(_ profile: SigningProfile, certificate: SigningCertificate) -> Bool {
        // Team ID 是第一层授权边界；两边都有值但不一致时绝不能配对。
        if !profile.teamID.isEmpty && !certificate.teamID.isEmpty
            && profile.teamID != certificate.teamID {
            return false
        }

        // 没有 DeveloperCertificates 的旧版/特殊描述文件，保留原有 Team ID 兼容规则。
        guard let allowedCertificates = profile.certificates,
              !allowedCertificates.isEmpty else { return true }

        let normalized: (String?) -> String = { value in
            (value ?? "")
                .replacingOccurrences(of: ":", with: "")
                .replacingOccurrences(of: " ", with: "")
                .uppercased()
        }
        let certificateFingerprint = normalized(certificate.fingerprint)
        let allowedFingerprints = allowedCertificates
            .map { normalized($0.fingerprint) }
            .filter { !$0.isEmpty }

        // 首选 SHA-256 指纹精确匹配，避免把同 Team 的其他证书误当成授权证书。
        if !certificateFingerprint.isEmpty && !allowedFingerprints.isEmpty {
            return allowedFingerprints.contains(certificateFingerprint)
        }

        // 某些历史导入记录/证书解析结果没有可用指纹时，才回退到证书序列号和颁发者双重校验。
        // 不能只凭 Team ID 放行，否则可能选中描述文件未授权的证书。
        let certificateSerial = normalized(certificate.serialNumber)
        let certificateIssuer = normalized(certificate.issuer)
        guard !certificateSerial.isEmpty, !certificateIssuer.isEmpty else { return false }

        return allowedCertificates.contains { allowed in
            normalized(allowed.serialNumber) == certificateSerial
                && normalized(allowed.issuer) == certificateIssuer
        }
    }

    func bestProfile(for bundleID: String, certificate: SigningCertificate?) -> SigningProfile? {
        let now = Date()
        var best: SigningProfile?
        for candidate in profiles {
            if let expiry = candidate.expiresAt, expiry <= now { continue }
            guard candidate.covers(bundleID: bundleID) else { continue }
            if let certificate, !profileAuthorizesCertificate(candidate, certificate: certificate) { continue }
            if let current = best {
                if isBetterProfile(candidate, than: current, for: bundleID) {
                    best = candidate
                }
            } else {
                best = candidate
            }
        }
        return best
    }

    @discardableResult
    func selectBestProfile(for bundleID: String, certificate: SigningCertificate?) -> SigningProfile? {
        guard let best = bestProfile(for: bundleID, certificate: certificate) else { return nil }
        selectedProfileID = best.id
        if let certificate {
            selectedCertificateID = certificate.id
        } else if let match = certificates.first(where: { $0.teamID == best.teamID }) {
            selectedCertificateID = match.id
        }
        save()
        return best
    }

    func selectCertificate(_ id: UUID?) {
        selectedCertificateID = id
        pairProfileToCertificate()
        save()
    }

    func selectProfile(_ id: UUID?) {
        selectedProfileID = id
        pairCertificateToProfile()
        save()
    }

    private func pairProfileToCertificate() {
        guard let certificate = selectedCertificate else { return }
        let now = Date()
        var best: SigningProfile?
        for candidate in profiles {
            if let expiry = candidate.expiresAt, expiry <= now { continue }
            guard profileAuthorizesCertificate(candidate, certificate: certificate) else { continue }
            if let current = best {
                let candidateUniversal = candidate.isEnterprise && candidate.bundleIDPattern == "*"
                let currentUniversal = current.isEnterprise && current.bundleIDPattern == "*"
                if candidateUniversal != currentUniversal {
                    if candidateUniversal { best = candidate }
                } else if candidate.isWildcard != current.isWildcard {
                    if candidate.isWildcard { best = candidate }
                } else if (candidate.expiresAt ?? .distantFuture) > (current.expiresAt ?? .distantFuture) {
                    best = candidate
                }
            } else {
                best = candidate
            }
        }
        if let best { selectedProfileID = best.id }
    }

    private func pairCertificateToProfile() {
        guard let profile = selectedProfile else { return }
        let now = Date()
        var best: SigningCertificate?
        for candidate in certificates {
            if let expiry = candidate.expiresAt, expiry <= now { continue }
            guard profileAuthorizesCertificate(profile, certificate: candidate) else { continue }
            if let current = best {
                if (candidate.expiresAt ?? .distantFuture) > (current.expiresAt ?? .distantFuture) {
                    best = candidate
                }
            } else {
                best = candidate
            }
        }
        if let best { selectedCertificateID = best.id }
    }

    func importInjection(from source: URL, isFramework: Bool) throws -> URL {
        let destination = injectionDirectory.appendingPathComponent("\(UUID().uuidString)-\(source.lastPathComponent)")
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        do {
            try FileManager.default.copyItem(at: source, to: destination)
        } catch {
            throw SigningStoreError.fileWriteFailed
        }
        return destination
    }

    func deleteCertificate(_ certificate: SigningCertificate) {
        try? FileManager.default.removeItem(at: certificateURL(for: certificate))
        SigningKeychain.delete(account: certificate.id.uuidString)
        try? FileManager.default.removeItem(at: secretsDirectory.appendingPathComponent("\(certificate.id.uuidString).txt"))
        certificates.removeAll { $0.id == certificate.id }
        if selectedCertificateID == certificate.id {
            selectedCertificateID = certificates.first?.id
        }
        save()
    }

    func deleteProfile(_ profile: SigningProfile) {
        try? FileManager.default.removeItem(at: profileURL(for: profile))
        profiles.removeAll { $0.id == profile.id }
        if selectedProfileID == profile.id {
            selectedProfileID = profiles.first?.id
        }
        save()
    }

    func newSignedOutputURL(for source: URL) -> URL {
        let stem = source.deletingPathExtension().lastPathComponent
        let base = signedOutputDirectory.appendingPathComponent("\(stem)-signed.ipa")
        if !FileManager.default.fileExists(atPath: base.path) { return base }
        let stamp = Int(Date().timeIntervalSince1970)
        return signedOutputDirectory.appendingPathComponent("\(stem)-signed-\(stamp).ipa")
    }

    private func load() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: rootURL.appendingPathComponent("certificates.json")),
           let decoded = try? decoder.decode([SigningCertificate].self, from: data) {
            certificates = decoded.filter { FileManager.default.fileExists(atPath: certificatesDirectory.appendingPathComponent($0.fileName).path) }
        }
        if let data = try? Data(contentsOf: rootURL.appendingPathComponent("profiles.json")),
           let decoded = try? decoder.decode([SigningProfile].self, from: data) {
            profiles = decoded.filter { FileManager.default.fileExists(atPath: profilesDirectory.appendingPathComponent($0.fileName).path) }
        }

        var enriched = false
        for index in profiles.indices {
            let item = profiles[index]
            guard item.certificates == nil || item.entitlementsData == nil || item.entitlementKeys == nil || item.provisionedDevices == nil || item.profileUUID == nil else { continue }
            guard let data = try? Data(contentsOf: profilesDirectory.appendingPathComponent(item.fileName)),
                  let metadata = try? SigningParser.profile(data: data) else { continue }
            var updated = item
            updated.certificates = metadata.certificates
            updated.entitlementsData = metadata.entitlementsData
            updated.entitlementKeys = metadata.entitlementKeys
            updated.entitlementDescriptions = metadata.entitlementDescriptions
            updated.profileUUID = metadata.uuid
            updated.provisionsAllDevices = metadata.provisionsAllDevices
            updated.provisionedDevices = metadata.provisionedDevices
            profiles[index] = updated
            enriched = true
        }

        if let raw = UserDefaults.standard.string(forKey: selectedCertificateKey), let id = UUID(uuidString: raw) {
            selectedCertificateID = certificates.contains(where: { $0.id == id }) ? id : certificates.first?.id
        } else {
            selectedCertificateID = certificates.first?.id
        }
        if let raw = UserDefaults.standard.string(forKey: selectedProfileKey), let id = UUID(uuidString: raw) {
            selectedProfileID = profiles.contains(where: { $0.id == id }) ? id : profiles.first?.id
        } else {
            selectedProfileID = profiles.first?.id
        }
        if enriched { save() }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(certificates) {
            try? data.write(to: rootURL.appendingPathComponent("certificates.json"), options: .atomic)
        }
        if let data = try? encoder.encode(profiles) {
            try? data.write(to: rootURL.appendingPathComponent("profiles.json"), options: .atomic)
        }
        UserDefaults.standard.set(selectedCertificateID?.uuidString, forKey: selectedCertificateKey)
        UserDefaults.standard.set(selectedProfileID?.uuidString, forKey: selectedProfileKey)
    }
}

enum SigningParser {
    struct CertificateMetadata: Sendable {
        let commonName: String
        let teamID: String
        let expiresAt: Date?
        var notBefore: Date? = nil
        var serialNumber: String? = nil
        var fingerprint: String? = nil
        var issuer: String? = nil
        var subject: String? = nil
    }

    struct ProfileMetadata: Sendable {
        let name: String
        var uuid: String? = nil
        let applicationIdentifier: String
        let bundleIDPattern: String
        let teamID: String
        let teamName: String
        let expiresAt: Date?
        let deviceCount: Int
        let isEnterprise: Bool
        var provisionsAllDevices: Bool = false
        var provisionedDevices: [String] = []
        let platforms: [String]
        var certificates: [ProfileCertificate] = []
        var entitlementsData: Data? = nil
        var entitlementKeys: [String] = []
        var entitlementDescriptions: [String: String] = [:]
    }

    static func certificate(data: Data, password: String) throws -> CertificateMetadata {
        CertImportLog.add("p12 \(data.count) bytes, password length \(password.count)")

        // 先走 OpenSSL：它同时支持老式 PBE-SHA1/3DES 和新式 PBES2 + AES-256，
        // 而苹果的 SecPKCS12Import 遇到后者只会返回 errSecDecode。
        let openssl = Zsign.certificateDERWithError(p12Data: data, password: password)
        var der = openssl.data
        let opensslResult = der == nil ? "nil (\(openssl.error))" : "\(der!.count) bytes"
        CertImportLog.add("openssl -> " + opensslResult)

        var status: OSStatus = errSecSuccess
        if der == nil {
            var items: CFArray?
            let options = [kSecImportExportPassphrase as String: password] as CFDictionary
            status = SecPKCS12Import(data as CFData, options, &items)
            CertImportLog.add("SecPKCS12Import -> \(status)")

            if status == errSecSuccess,
               let list = items as? [[String: Any]],
               let identityValue = list.first?[kSecImportItemIdentity as String] {
                // SecPKCS12Import guarantees this entry is a SecIdentity on success.
                // Unwrap the dictionary value separately; a conditional cast to
                // SecIdentity is diagnosed by Swift as an always-succeeding cast.
                let identity = identityValue as! SecIdentity
                var certificate: SecCertificate?
                if SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess, let certificate {
                    der = SecCertificateCopyData(certificate) as Data
                }
            }
        }

        guard let der else {
            CertImportLog.add("both parsers failed")
            let opensslMessage = openssl.error.lowercased()
            let passwordFailureMarkers = [
                "mac verify failure",
                "pkcs12 cipherfinal error",
                "bad decrypt"
            ]
            let likelyBadPassword = status == errSecAuthFailed
                || passwordFailureMarkers.contains(where: { opensslMessage.contains($0) })
            if likelyBadPassword {
                throw SigningStoreError.badPassword
            }
            throw SigningStoreError.invalidCertificate
        }
        let parsed = SigningX509.parse(der)
        return CertificateMetadata(
            commonName: parsed.commonName ?? "Certificate",
            teamID: parsed.teamID ?? "",
            expiresAt: parsed.notAfter,
            notBefore: parsed.notBefore,
            serialNumber: parsed.serialNumber,
            fingerprint: parsed.fingerprint,
            issuer: parsed.issuer,
            subject: parsed.subject
        )
    }

    static func profile(data: Data) throws -> ProfileMetadata {
        // Some file providers deliver a raw plist (including binary plist); standard
        // mobileprovision files usually wrap an XML plist in CMS data.
        let directPlist = try? PropertyListSerialization.propertyList(from: data, format: nil)
        let plist: [String: Any]
        if let dictionary = directPlist as? [String: Any] {
            plist = dictionary
        } else {
            guard let start = data.range(of: Data("<?xml".utf8)) ?? data.range(of: Data("<plist".utf8)),
                  let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex) else {
                throw SigningStoreError.invalidProfile
            }
            let xml = Data(data[start.lowerBound..<end.upperBound])
            guard let dictionary = try? PropertyListSerialization.propertyList(from: xml, format: nil) as? [String: Any] else {
                throw SigningStoreError.invalidProfile
            }
            plist = dictionary
        }

        let name = (plist["Name"] as? String) ?? "Provisioning Profile"
        let teamNames = plist["TeamIdentifier"] as? [String] ?? []
        let teamName = (plist["TeamName"] as? String) ?? ""
        let entitlements = plist["Entitlements"] as? [String: Any] ?? [:]
        let applicationIdentifier = (entitlements["application-identifier"] as? String) ?? ""
        guard let uuid = plist["UUID"] as? String, !uuid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              teamNames.contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
              !applicationIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let expirationDate = dateValue(plist["ExpirationDate"]) else {
            throw SigningStoreError.invalidProfile
        }
        let bundleIDPattern: String
        if let dot = applicationIdentifier.firstIndex(of: ".") {
            bundleIDPattern = String(applicationIdentifier[applicationIdentifier.index(after: dot)...])
        } else {
            bundleIDPattern = applicationIdentifier
        }
        let devices = plist["ProvisionedDevices"] as? [String] ?? []
        let provisionsAllDevices = (plist["ProvisionsAllDevices"] as? Bool) ?? false
        let isEnterprise = provisionsAllDevices
        let platforms = plist["Platform"] as? [String] ?? []
        let expiresAt = expirationDate
        let developerCertificates = (plist["DeveloperCertificates"] as? [Data] ?? []).map { der -> ProfileCertificate in
            let parsed = SigningX509.parse(der)
            return ProfileCertificate(
                id: UUID(),
                commonName: parsed.commonName ?? "Certificate",
                teamID: parsed.teamID ?? "",
                serialNumber: parsed.serialNumber,
                fingerprint: parsed.fingerprint,
                issuer: parsed.issuer,
                subject: parsed.subject,
                notBefore: parsed.notBefore,
                notAfter: parsed.notAfter
            )
        }
        let entitlementsData = try? PropertyListSerialization.data(fromPropertyList: entitlements, format: .xml, options: 0)
        let entitlementKeys = entitlements.keys.sorted()
        var entitlementDescriptions: [String: String] = [:]
        for (key, value) in entitlements {
            entitlementDescriptions[key] = describeValue(value)
        }

        return ProfileMetadata(
            name: name,
            uuid: uuid,
            applicationIdentifier: applicationIdentifier,
            bundleIDPattern: bundleIDPattern,
            teamID: teamNames.first ?? "",
            teamName: teamName,
            expiresAt: expiresAt,
            deviceCount: devices.count,
            isEnterprise: isEnterprise,
            provisionsAllDevices: provisionsAllDevices,
            provisionedDevices: devices,
            platforms: platforms,
            certificates: developerCertificates,
            entitlementsData: entitlementsData,
            entitlementKeys: entitlementKeys,
            entitlementDescriptions: entitlementDescriptions
        )
    }

    private static func describeValue(_ value: Any) -> String {
        if let string = value as? String { return string }
        if let bool = value as? Bool { return bool ? "true" : "false" }
        if let number = value as? NSNumber { return number.stringValue }
        if let array = value as? [Any] {
            let parts = array.prefix(4).map { describeValue($0) }
            let suffix = array.count > 4 ? ", …" : ""
            return "[" + parts.joined(separator: ", ") + suffix + "]"
        }
        if let dict = value as? [String: Any] {
            let parts = dict.keys.sorted().prefix(4).map { key in
                "\(key): \(describeValue(dict[key]!))"
            }
            let suffix = dict.count > 4 ? ", …" : ""
            return "{" + parts.joined(separator: ", ") + suffix + "}"
        }
        if let data = value as? Data { return "<\(data.count) bytes>" }
        return String(describing: value)
    }

    private static func dateValue(_ raw: Any?) -> Date? {
        if let date = raw as? Date { return date }
        if let number = raw as? NSNumber { return Date(timeIntervalSince1970: number.doubleValue) }
        if let string = raw as? String {
            let iso = ISO8601DateFormatter()
            return iso.date(from: string)
        }
        return nil
    }
}

private enum SigningX509 {
    struct Parsed {
        let commonName: String?
        let organization: String?
        let teamID: String?
        let issuerCommonName: String?
        let issuerOrganization: String?
        let serialNumber: String?
        let notBefore: Date?
        let notAfter: Date?
        let fingerprint: String
        let subject: String
        let issuer: String
    }

    private struct Node {
        let tag: UInt8
        let contentStart: Int
        let contentLength: Int
        var end: Int { contentStart + contentLength }
    }

    private struct NameInfo {
        var commonName: String?
        var organization: String?
        var organizationalUnit: String?

        var text: String {
            var parts: [String] = []
            if let commonName { parts.append("CN=\(commonName)") }
            if let organizationalUnit { parts.append("OU=\(organizationalUnit)") }
            if let organization { parts.append("O=\(organization)") }
            return parts.joined(separator: ", ")
        }
    }

    static func parse(_ data: Data) -> Parsed {
        let fingerprint = sha256(data)
        let empty = Parsed(
            commonName: nil,
            organization: nil,
            teamID: nil,
            issuerCommonName: nil,
            issuerOrganization: nil,
            serialNumber: nil,
            notBefore: nil,
            notAfter: nil,
            fingerprint: fingerprint,
            subject: "",
            issuer: ""
        )

        guard let outer = node(data, 0), outer.tag == 0x30,
              let tbs = node(data, outer.contentStart), tbs.tag == 0x30,
              let children = optionalChildren(data, tbs) else {
            return empty
        }

        var index = 0
        if children.first?.tag == 0xA0 { index = 1 }
        guard children.count > index + 4 else { return empty }

        let serialNode = children[index]
        let issuerNode = children[index + 2]
        let validityNode = children[index + 3]
        let subjectNode = children[index + 4]

        let serial = hex(data[serialNode.contentStart..<serialNode.end])
        let times = optionalChildren(data, validityNode) ?? []
        let notBefore = times.count > 0 ? timeValue(data, times[0]) : nil
        let notAfter = times.count > 1 ? timeValue(data, times[1]) : nil
        let subject = nameInfo(data, subjectNode)
        let issuer = nameInfo(data, issuerNode)

        return Parsed(
            commonName: subject.commonName,
            organization: subject.organization,
            teamID: subject.organizationalUnit,
            issuerCommonName: issuer.commonName,
            issuerOrganization: issuer.organization,
            serialNumber: serial,
            notBefore: notBefore,
            notAfter: notAfter,
            fingerprint: fingerprint,
            subject: subject.text,
            issuer: issuer.text
        )
    }

    private static func nameInfo(_ data: Data, _ node: Node) -> NameInfo {
        var info = NameInfo()
        guard let rdns = optionalChildren(data, node) else { return info }
        for rdn in rdns {
            guard let attributes = optionalChildren(data, rdn) else { continue }
            for attribute in attributes {
                guard let parts = optionalChildren(data, attribute), parts.count >= 2, parts[0].tag == 0x06 else { continue }
                let oid = data[parts[0].contentStart..<parts[0].end]
                guard let value = stringValue(data, parts[1]) else { continue }
                if oid.elementsEqual([0x55, 0x04, 0x03]) {
                    info.commonName = value
                } else if oid.elementsEqual([0x55, 0x04, 0x0A]) {
                    info.organization = value
                } else if oid.elementsEqual([0x55, 0x04, 0x0B]) {
                    info.organizationalUnit = value
                }
            }
        }
        return info
    }

    private static func node(_ data: Data, _ offset: Int) -> Node? {
        guard offset + 2 <= data.count else { return nil }
        let tag = data[offset]
        let first = data[offset + 1]
        var headerLength = 2
        var length = 0
        if first & 0x80 == 0 {
            length = Int(first)
        } else {
            let count = Int(first & 0x7F)
            guard count > 0, count <= 4, offset + 2 + count <= data.count else { return nil }
            headerLength = 2 + count
            for i in 0..<count {
                length = (length << 8) | Int(data[offset + 2 + i])
            }
        }
        let contentStart = offset + headerLength
        guard length >= 0, contentStart + length <= data.count else { return nil }
        return Node(tag: tag, contentStart: contentStart, contentLength: length)
    }

    private static func optionalChildren(_ data: Data, _ parent: Node) -> [Node]? {
        guard parent.contentLength > 0 else { return [] }
        var result: [Node] = []
        var offset = parent.contentStart
        while offset < parent.end {
            guard let child = node(data, offset), child.end > offset else { return nil }
            result.append(child)
            offset = child.end
        }
        return result
    }

    private static func stringValue(_ data: Data, _ node: Node) -> String? {
        let value = data[node.contentStart..<node.end]
        switch node.tag {
        case 0x0C:
            return String(data: value, encoding: .utf8)
        case 0x13, 0x16:
            return String(data: value, encoding: .ascii)
        case 0x14, 0x1E:
            return String(data: value, encoding: .isoLatin1)
        default:
            return String(data: value, encoding: .utf8) ?? String(data: value, encoding: .ascii)
        }
    }

    private static func timeValue(_ data: Data, _ node: Node) -> Date? {
        guard let raw = String(data: data[node.contentStart..<node.end], encoding: .ascii) else { return nil }
        let value = raw.hasSuffix("Z") ? String(raw.dropLast()) : raw
        guard value.count == 12 || value.count == 14 || value.count == 10 else { return nil }
        let isGeneralized = node.tag == 0x18
        let year: Int
        let rest: Substring
        if isGeneralized {
            guard value.count >= 14, let parsed = Int(value.prefix(4)) else { return nil }
            year = parsed
            rest = value.dropFirst(4)
        } else {
            guard value.count >= 10, let parsed = Int(value.prefix(2)) else { return nil }
            year = parsed < 50 ? 2000 + parsed : 1900 + parsed
            rest = value.dropFirst(2)
        }
        guard rest.count >= 8 else { return nil }
        let chars = Array(rest)
        guard let month = Int(String(chars[0...1])),
              let day = Int(String(chars[2...3])),
              let hour = Int(String(chars[4...5])),
              let minute = Int(String(chars[6...7])) else { return nil }
        let second = chars.count >= 10 ? Int(String(chars[8...9])) ?? 0 : 0
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        components.timeZone = TimeZone(secondsFromGMT: 0)
        return Calendar(identifier: .gregorian).date(from: components)
    }

    private static func hex(_ data: Data) -> String {
        data.map { String(format: "%02X", $0) }.joined()
    }

    private static func sha256(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02X", $0) }.joined(separator: ":")
    }
}

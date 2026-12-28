import Foundation
import UIKit
import ZIPFoundation

/// Where a package came from. Display only: the install decision never branches on it.
enum PackageSource: String, CaseIterable {
    case appStore, testFlight, local

    var label: String {
        switch self {
        case .appStore: return "App Store"
        case .testFlight: return "TestFlight"
        case .local: return AppText.text("本地")
        }
    }
}

/// How to deliver a package. The user picks once and the choice is remembered.
enum InstallMethod: String, CaseIterable, Identifiable {
    case native, overTheAir, save

    var id: String { rawValue }

    var label: String {
        switch self {
        case .native: return AppText.text("原生安装")
        case .overTheAir: return AppText.text("OTA 安装")
        case .save: return AppText.text("仅保存 / 分享")
        }
    }
}

/// 用户在「安装设置」里选的方式，换算成 Coordinator 认识的通道。
/// 页面四个标签里，证书和代理在 Coordinator 层都归 OTA 通道。
@MainActor
enum InstallMethodResolver {
    static func preferred(usesNative: Bool, automatic: Bool, localCert: Bool) -> InstallMethod {
        if usesNative { return .native }
        return .overTheAir   // 一键 / 本机证书 / 代理 都走 OTA 通道
    }

    /// 选出真正可用的方式：偏好不可用时（没配对、没连 LocalDevVPN），
    /// 只要存在已签名产物就降级到一键安装，避免直接弹「操作未完成」。
    static func resolve(package: URL,
                        usesNative: Bool, automatic: Bool, localCert: Bool,
                        installation: InstallationService? = nil) -> InstallMethod {
        let coordinator = InstallCoordinator.shared
        let want = preferred(usesNative: usesNative, automatic: automatic, localCert: localCert)
        if coordinator.capability(for: want, package: package, installation: installation).available {
            return want
        }
        if want == .native,
           coordinator.capability(for: .overTheAir, package: package, installation: nil).available {
            return .overTheAir
        }
        return want
    }
}

struct InstallCapability: Equatable {
    enum UnavailableKind: Equatable {
        case missingPackage
        case unsupportedOS
        case needsNativeChannel
        case needsSignedPackage
        case serviceNotReady
    }

    var available: Bool
    /// Plain-language reason, shown next to a disabled option. No protocol jargon.
    var reason: String?
    var unavailableKind: UnavailableKind? = nil
}

struct InstallOutcome {
    var upgraded: Bool
    var installed: Bool
    var signedOrOTA: Bool
}

/// The single install entry for every package, whatever produced it.
///
/// `accept` does not look at `PackageSource`; the source is only displayed. The method
/// decides behaviour, and an unavailable method explains itself instead of failing deep
/// inside the installer.
@MainActor
final class InstallCoordinator {
    static let shared = InstallCoordinator()

    private let methodKey = "install.method"

    var preferredMethod: InstallMethod {
        get { InstallMethod(rawValue: UserDefaults.standard.string(forKey: methodKey) ?? "") ?? .overTheAir }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: methodKey) }
    }

    /// Capability check before any call into the installer: a disabled option must not
    /// produce an error the user cannot act on.
    func capability(for method: InstallMethod, package: URL,
                    installation: InstallationService? = nil) -> InstallCapability {
        switch method {
        case .native:
            guard FileManager.default.fileExists(atPath: package.path) else {
                return InstallCapability(available: false,
                                         reason: AppText.text("找不到安装包"),
                                         unavailableKind: .missingPackage)
            }
            guard NativeInstaller.isSystemVersionSupported else {
                return InstallCapability(available: false,
                                         reason: AppText.text("原生安装需要 iOS 17.4 及以上系统"),
                                         unavailableKind: .unsupportedOS)
            }
            guard NativeInstaller.hasPairingFile else {
                return InstallCapability(available: false,
                                         reason: AppText.text("需要先在「安装设置」里连接本机通道，并保持 Wi-Fi 开启"),
                                         unavailableKind: .needsNativeChannel)
            }
            return InstallCapability(available: true, reason: nil, unavailableKind: nil)
        case .overTheAir:
            guard Self.resolvableSignedPackage(for: package) != nil else {
                return InstallCapability(available: false,
                                         reason: AppText.text("请先签名后再安装"),
                                         unavailableKind: .needsSignedPackage)
            }
            guard installation != nil else {
                return InstallCapability(available: false,
                                         reason: AppText.text("安装服务尚未就绪"),
                                         unavailableKind: .serviceNotReady)
            }
            return InstallCapability(available: true, reason: nil, unavailableKind: nil)
        case .save:
            return InstallCapability(available: true, reason: nil, unavailableKind: nil)
        }
    }

    /// One entry point. `source` is carried for display and bookkeeping only.
    func accept(package: URL, bundleID: String, source: PackageSource,
                method: InstallMethod, installation: InstallationService? = nil,
                progress: @escaping @Sendable (String) -> Void) async throws -> InstallOutcome {
        preferredMethod = method
        let capability = capability(for: method, package: package, installation: installation)
        guard capability.available else {
            throw InstallFailure(message: capability.reason ?? AppText.text("当前不可用"),
                                 retryable: false,
                                 needsNativeChannel: capability.unavailableKind == .needsNativeChannel)
        }

        switch method {
        case .native:
            do {
                let outcome = try await NativeInstaller.install(package: package, bundleID: bundleID) { phase in
                    progress(Self.text(for: phase))
                }
                let installed = outcome.after?.installed ?? true
                return InstallOutcome(upgraded: outcome.upgraded, installed: installed, signedOrOTA: false)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw Self.failure(from: error, package: package)
            }
        case .overTheAir:
            guard let installation else {
                throw InstallFailure(message: AppText.text("安装服务尚未就绪"), retryable: true)
            }
            guard let signed = Self.resolvableSignedPackage(for: package) else {
                throw InstallFailure(message: AppText.text("请先签名后再安装"), retryable: false)
            }
            do {
                let name = signed.deletingPathExtension().lastPathComponent
                // The install manifest requires a non-empty version. Read the
                // actual version from the signed IPA instead of passing an empty string.
                let packageInfo = try PackageService.inspect(signed)
                let version = packageInfo.version.trimmingCharacters(in: .whitespacesAndNewlines)
                let actualBundleID = packageInfo.bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !version.isEmpty else {
                    throw InstallFailure(message: AppText.text("安装包缺少版本号，无法生成安装链接。"), retryable: false)
                }
                guard !actualBundleID.isEmpty else {
                    throw InstallFailure(message: AppText.text("签名后的安装包缺少有效 Bundle ID，无法生成安装链接。"), retryable: false)
                }
                let job = DownloadJob(app: StoreApp(id: actualBundleID, name: name, bundleID: actualBundleID, version: version), status: .completed)
                let installURL = try await installation.automaticInstallURL(job: job, file: signed)
                let opened = await UIApplication.shared.open(installURL)
                guard opened else {
                    throw InstallFailure(message: AppText.text("安装失败") + "\n" + AppText.text("安装包已保存在本地，可重试或改为分享。"),
                                         retryable: true)
                }
                return InstallOutcome(upgraded: false, installed: true, signedOrOTA: true)
            } catch let failure as InstallFailure {
                throw failure
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw Self.failure(from: error, package: package)
            }
        case .save:
            return InstallOutcome(upgraded: false, installed: false, signedOrOTA: false)
        }
    }

    // MARK: - 签名包解析

    nonisolated static func signedSibling(of package: URL) -> URL {
        package.deletingLastPathComponent()
            .appendingPathComponent(package.deletingPathExtension().lastPathComponent + "-signed.ipa")
    }

    /// 包自身是否已签名。IPA 是 ZIP 容器，必须检查压缩包内部的 App 签名文件。
    nonisolated static func appearsSigned(_ package: URL) -> Bool {
        let fm = FileManager.default

        // 兼容传入已解包的 .app 目录。
        if (try? package.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            let probes = [
                package.appendingPathComponent("embedded.mobileprovision"),
                package.appendingPathComponent("_CodeSignature/CodeResources"),
            ]
            return probes.contains { fm.fileExists(atPath: $0.path) }
        }

        // IPA 内的签名痕迹位于 Payload/<名称>.app/ 下，而不是 IPA 文件系统路径下。
        guard let archive = try? ZIPFoundation.Archive(url: package, accessMode: .read) else {
            return false
        }
        for entry in archive {
            let path = entry.path
            guard path.hasPrefix("Payload/"),
                  path.contains(".app/") else { continue }
            if path.hasSuffix(".app/embedded.mobileprovision")
                || path.hasSuffix(".app/_CodeSignature/CodeResources") {
                return true
            }
        }
        return false
    }

    /// 解析真正已签名的包：先看自己，再回退 -signed 兄弟文件
    nonisolated static func resolvableSignedPackage(for package: URL) -> URL? {
        if appearsSigned(package) { return package }
        let sib = signedSibling(of: package)
        return FileManager.default.fileExists(atPath: sib.path) ? sib : nil
    }

    // MARK: text

    nonisolated private static func text(for phase: NativeInstaller.Phase) -> String {
        switch phase {
        case .connecting: return AppText.text("连接本机通道…")
        case let .uploading(value): return AppText.text("传输安装包 \(Int(value * 100))%")
        case let .installing(value): return AppText.text("安装中 \(Int(value * 100))%")
        }
    }

    /// Rewrites an installer error into a stage-labelled, actionable sentence and keeps the
    /// package path so the user knows the file is still there.
    nonisolated private static func failure(from error: Error, package: URL) -> InstallFailure {
        let stage: String
        let retryable = true
        var needsChannel = false
        if let native = error as? NativeInstaller.Failure {
            switch native.stage {
            case "connect", "pairing_file", "pairing", "tunnel":
                stage = AppText.text("未能连接本机安装通道。请在「安装设置」里连接通道后重试")
                needsChannel = true
            case "upload":
                stage = AppText.text("安装包传输中断")
            case "install":
                stage = AppText.text("安装阶段失败")
            default:
                stage = AppText.text("安装失败")
            }
        } else {
            let raw = error.localizedDescription
            let lower = raw.lowercased()
            if raw.contains("连接本机安装服务") || raw.contains("LocalDevVPN") || lower.contains("tunnel") || lower.contains("pair") {
                stage = AppText.text("未能连接本机安装通道。请在「安装设置」里连接通道后重试")
                needsChannel = true
            } else if raw.contains("上传") || lower.contains("upload") {
                stage = AppText.text("安装包传输中断")
            } else if raw.contains("安装") || lower.contains("install") {
                stage = AppText.text("安装阶段失败")
            } else {
                stage = AppText.text("安装失败")
            }
        }
        let kept = "\n" + AppText.text("安装包已保存在本地，可重试或改为分享。")
        return InstallFailure(message: stage + kept, retryable: retryable, needsNativeChannel: needsChannel)
    }
}

struct InstallFailure: LocalizedError {
    let message: String
    let retryable: Bool
    var needsNativeChannel: Bool = false
    var errorDescription: String? { message }
}
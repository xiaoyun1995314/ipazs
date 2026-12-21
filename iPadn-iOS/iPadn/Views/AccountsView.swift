import SwiftUI

/// App Store-style account page: profile header, accounts, settings.
struct AccountsView: View {
    @EnvironmentObject private var store: ToolStore
    let announcement: SourceAnnouncement?

    init(announcement: SourceAnnouncement? = nil) {
        self.announcement = announcement
    }

    var body: some View {
        AccountsListContent(store: store, announcement: announcement)
            .overlay { AccountRemovingOverlay(store: store) }
    }
}

/// Isolated from `ToolStore`'s broad `@Published` updates (owned list, search, settings)
/// so switching accounts or background syncing never forces the entire `List` to rebuild.
private struct AccountsListContent: View {
    let store: ToolStore
    let announcement: SourceAnnouncement?
    @EnvironmentObject private var apple: AppleService
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var deleting: AppleAccount?
    @State private var signingOut = false
    @State private var headerAway = false

    var body: some View {
        List {
            Section {
                PageHeader(title: "账号")
                    .onScrolledUnderBar { headerAway = $0 }
                    .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 16))
            }
            .listRowBackground(Color.clear).listRowSeparator(.hidden)
            if let error = apple.accountStorageError { Section { InlineIssue(message: error) } }
            AccountLoginPromptSection(isLoggedIn: apple.active != nil)
            AccountListSection(
                accounts: apple.accounts,
                activeID: apple.activeID,
                onSelect: { account in
                    if account.needsReauthentication {
                        store.accountNav.push(.reauthenticate(account.id))
                        UX.feedback()
                    } else {
                        guard apple.activeID != account.id else { return }
                        apple.select(account.id)
                        UX.feedback()
                    }
                },
                onDelete: { deleting = $0 }
            )
            if let announcement {
                AccountAnnouncementListRow(announcement: announcement)
            }
            AccountUtilityRows(store: store)
            if let account = apple.active {
                Section {
                    StorefrontRegionRow(account: account)
                }
            }
            if apple.active != nil {
                Section {
                    Button("退出登录", role: .destructive) { signingOut = true }
                        .frame(maxWidth: .infinity)
                        .actionConfirmation(isPresented: $signingOut, title: "退出当前账号？", message: "账号仍会保留，可随时切换回来。", confirmTitle: "退出登录") {
                            apple.select(nil)
                        }
                }
            }
        }
        .animation(UX.motion(reduceMotion), value: apple.accounts.map(\.id))
        .toolPage().rootTabBar("账号", headerScrolledAway: headerAway)
        .actionConfirmation(isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), title: "移除账号？", message: removalMessage, confirmTitle: "移除账号") {
            guard let id = deleting?.id else { return }
            Task {
                do { try await store.deleteAccount(id); store.infoMessage = AppText.text("已移除账号") } catch { store.errorMessage = error.localizedDescription }
            }
            deleting = nil
        }
    }

    /// The account ID, then what removing it means for this device.
    private var removalMessage: LocalizedStringKey {
        let id = deleting?.id ?? ""
        return deleting?.id == apple.activeID
            ? "\(id)\n这是当前下载账号，移除后将退出登录。\n已下载的安装包会保留。"
            : "\(id)\n已下载的安装包会保留。"
    }
}


/// 登录入口独立成视图，避免账号页父级 List 承载过多条件分支。
private struct AccountLoginPromptSection: View {
    let isLoggedIn: Bool

    var body: some View {
        Section {
            if !isLoggedIn {
                NavigationLink(value: AccountRoute.login) {
                    HStack(spacing: 14) {
                        AccountAvatar(account: nil, size: 60)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("登录 Apple 账户").font(.title2.weight(.bold))
                            Text("同步已购项目并下载你拥有许可的应用").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }.padding(.vertical, 6)
                }
            }
        }
    }
}

/// 账号列表独立成视图；选择、侧滑删除仍由父视图管理状态。
private struct AccountListSection: View {
    let accounts: [AppleAccount]
    let activeID: String?
    let onSelect: (AppleAccount) -> Void
    let onDelete: (AppleAccount) -> Void

    var body: some View {
        if !accounts.isEmpty {
            Section {
                ForEach(accounts) { account in
                    let isActive = !account.needsReauthentication && account.id == activeID
                    Button {
                        onSelect(account)
                    } label: {
                        HStack(spacing: 12) {
                            AccountAvatar(account: account, size: 36)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(account.name.isEmpty ? account.id : account.name)
                                    .font(.body.weight(.bold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                if !account.name.isEmpty {
                                    Text(account.id).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                }
                                if account.needsReauthentication {
                                    Text("需重新登录以恢复下载凭据").font(.caption2).foregroundStyle(.orange).lineLimit(1)
                                }
                            }
                            Spacer(minLength: 8)
                            if account.needsReauthentication {
                                TagBadge(text: "重新登录", tint: .orange)
                                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                            } else if isActive {
                                Image(systemName: "checkmark")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(.tint)
                                    .accessibilityLabel("当前账号")
                            }
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(AccountRowButtonStyle())
                    .accessibilityHint(account.needsReauthentication
                                       ? AppText.text("点按输入密码重新登录此账号")
                                       : (isActive ? AppText.text("当前下载账号") : AppText.text("切换到此账号")))
                    .accessibilityIdentifier("account." + account.id)
                    .revealDelete(id: "account." + account.id, enabled: true,
                                  grouping: account.id == accounts.first?.id ? .first : .middle,
                                  separatorInset: 68, title: "移除") { onDelete(account) }
                }
                NavigationLink(value: AccountRoute.login) {
                    Label("添加账号", systemImage: "plus").font(.body.weight(.bold))
                }
            } footer: {
                Text(accounts.contains(where: \.needsReauthentication)
                     ? "点按切换下载账号，点按带「重新登录」标记的账号可补全登录凭据，侧滑可移除。"
                     : "点按切换下载账号，侧滑移除。")
            }
        }
    }
}

/// 将公告的定时可见性与账号主页 List 隔离，避免 AnyView/TImelineView 增加父视图类型推断负担。
private struct AccountAnnouncementListRow: View {
    let announcement: SourceAnnouncement

    private var announcementText: String? {
        guard announcement.on == true,
              let value = announcement.text?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        return value
    }

    @ViewBuilder
    var body: some View {
        if let announcementText {
            Section {
                TimelineView(.periodic(from: .now, by: 30)) { timeline in
                    if announcement.isVisible(at: timeline.date) {
                        AccountAnnouncementCard(announcement: announcement, text: announcementText)
                            .listRowSeparator(.hidden)
                    }
                }
            }
            .listRowSeparator(.hidden)
        }
    }
}

/// 账号页工具入口保留原有顺序；每个导航行独立成视图，降低 SwiftUI 泛型推断负担。
private struct AccountUtilityRows: View {
    let store: ToolStore

    var body: some View {
        BuiltinSourceToggleRow()
        AccountInstalledUtilityRows()
#if canImport(TestFlightKit)
        AccountTestFlightUtilityRow()
#endif
        AccountSettingsNavigationRow(store: store)
        AccountAboutNavigationRow(store: store)
    }
}

private struct AccountInstalledUtilityRows: View {
    @ViewBuilder
    var body: some View {
        if InstalledAppsView.isSupported {
            NavigationLink(value: AccountRoute.installedApps) {
                Label("本机应用", systemImage: "iphone").font(.body.weight(.bold))
            }
            .accessibilityIdentifier("accounts.installed-apps")
            NavigationLink(value: AccountRoute.wifiTransfer) {
                Label("Wi‑Fi 传输", systemImage: "laptopcomputer.and.arrow.down").font(.body.weight(.bold))
            }
            .accessibilityIdentifier("account.wifi-transfer")
        }
    }
}

#if canImport(TestFlightKit)
private struct AccountTestFlightUtilityRow: View {
    var body: some View {
        NavigationLink(value: AccountRoute.testFlight) {
            Label("TestFlight", systemImage: "airplane").font(.body.weight(.bold))
        }
        .accessibilityIdentifier("account.testflight")
    }
}
#endif

private struct AccountSettingsNavigationRow: View {
    let store: ToolStore

    var body: some View {
        NavigationLink(value: AccountRoute.settings(.root)) {
            AccountSettingsRow().font(.body.weight(.bold))
        }
        .accessibilityIdentifier("accounts.settings")
    }
}

private struct AccountAboutNavigationRow: View {
    let store: ToolStore

    var body: some View {
        NavigationLink(value: AccountRoute.support) {
            AccountAboutRow(store: store).font(.body.weight(.bold))
        }
        .accessibilityIdentifier("accounts.about")
    }
}

/// 公告卡片只存在于账号主页；进入设置等子页面时，AccountsView 离开导航栈根页，卡片自然消失。
private struct AccountAnnouncementCard: View {
    let announcement: SourceAnnouncement
    let text: String

    private var isRainbow: Bool {
        announcement.textColor?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "rainbow"
    }

    private var duration: Double {
        switch announcement.speed?.lowercased() {
        case "slow": return 20
        case "fast": return 7
        default: return 12
        }
    }

    /// 明确包含换行的公告按多行完整展示；单行公告保持原有横向循环效果。
    private var hasExplicitLines: Bool {
        text.contains("\n") || text.contains("\r")
    }

    var body: some View {
        Group {
            if hasExplicitLines {
                multilineAnnouncement
            } else {
                scrollingAnnouncement
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }

    private var multilineAnnouncement: some View {
        Text(text)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(foregroundStyle(phase: 0))
            .multilineTextAlignment(.leading)
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 10)
    }

    private var scrollingAnnouncement: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: false)) { timeline in
            GeometryReader { geometry in
                let phase = timeline.date.timeIntervalSinceReferenceDate
                    .truncatingRemainder(dividingBy: 4) / 4
                let measuredWidth = textWidth
                let travel = max(0, geometry.size.width + measuredWidth)
                let progress = timeline.date.timeIntervalSinceReferenceDate
                    .truncatingRemainder(dividingBy: duration) / duration
                let x = measuredWidth > geometry.size.width
                    ? geometry.size.width - progress * travel
                    : max(0, (geometry.size.width - measuredWidth) / 2)

                Text(text)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(foregroundStyle(phase: phase))
                    .lineLimit(1)
                    .fixedSize()
                    .background {
                        GeometryReader { textGeometry in
                            Color.clear.preference(
                                key: AccountAnnouncementTextWidthKey.self,
                                value: textGeometry.size.width
                            )
                        }
                    }
                    .offset(x: x)
                    .frame(height: 48, alignment: .leading)
                    .onPreferenceChange(AccountAnnouncementTextWidthKey.self) { width in
                        guard width > 0 else { return }
                        textWidth = width
                    }
            }
            .frame(height: 48)
            .clipped()
        }
    }

    @State private var textWidth: CGFloat = 0

    private func foregroundStyle(phase: Double) -> AnyShapeStyle {
        if isRainbow {
            let colors: [Color] = [.red, .orange, .yellow, .green, .cyan, .blue, .purple, .red]
            let shift = phase * 2
            return AnyShapeStyle(
                LinearGradient(
                    colors: colors,
                    startPoint: UnitPoint(x: -1 + shift, y: 0.5),
                    endPoint: UnitPoint(x: shift, y: 0.5)
                )
            )
        }
        return AnyShapeStyle(Self.color(announcement.textColor, fallback: .primary))
    }

    private static func color(_ value: String?, fallback: Color) -> Color {
        guard var hex = value?.trimmingCharacters(in: .whitespacesAndNewlines), !hex.isEmpty else {
            return fallback
        }
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.count == 6, let number = UInt64(hex, radix: 16) else { return fallback }
        return Color(
            .sRGB,
            red: Double((number >> 16) & 0xFF) / 255,
            green: Double((number >> 8) & 0xFF) / 255,
            blue: Double(number & 0xFF) / 255,
            opacity: 1
        )
    }

}
private struct AccountAnnouncementTextWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

/// 登录后顶部大卡隐藏，商店地区单独作为一行显示在列表上方。
private struct StorefrontRegionRow: View {
    let account: AppleAccount
    var body: some View {
        HStack(spacing: 12) {
            Text(StoreService.storefrontFlag(account.storeFront))
                .font(.system(size: 23))
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text("商店地区")
                    .font(.body.weight(.bold))
                    .foregroundStyle(.primary)
                if let country = StoreService.storefrontDisplayName(account.storeFront) {
                    Text(country)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
        .padding(.vertical, 6)
    }
}

private struct ActiveAccountHeaderRow: View {
    let account: AppleAccount

    var body: some View {
        HStack(spacing: 14) {
            AccountAvatar(account: account, size: 60)
            VStack(alignment: .leading, spacing: 3) {
                Text(account.name.isEmpty ? account.id : account.name)
                    .font(.title3.weight(.semibold))
                    .lineLimit(1)
                Text(account.id)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let country = StoreService.storefrontDisplayName(account.storeFront) {
                    Text("\(StoreService.storefrontFlag(account.storeFront)) 商店地区：\(country)")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }
}

/// Keeps the row avatar and text crisp on tap instead of dimming the whole row,
/// preventing the circular avatar from flashing during account switches.
private struct AccountRowButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.revealSuppressesPress) private var suppressesPress
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed && !suppressesPress
        configuration.label
            .environment(\.isEnabled, enabled || suppressesPress)
            .opacity(enabled || suppressesPress ? 1 : 0.4)
            .scaleEffect(pressed && !reduceMotion ? 0.988 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: pressed ? 0.08 : 0.16), value: pressed)
    }
}

private struct AccountSettingsRow: View {
    var body: some View {
        Label("设置", systemImage: "gearshape")
            .font(.body.weight(.bold))
    }
}

// Keep the test-build workflow path trigger active for About-page verification.
private struct AccountAboutRow: View {
    @ObservedObject var store: ToolStore

    var body: some View {
        HStack {
            Label("关于 ipazs", systemImage: "info.circle")
                .font(.body.weight(.bold))
            if let update = store.appUpdate {
                Spacer()
                Text("可更新 v\(update.version)")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .foregroundStyle(UX.onAccent)
                    .background(UX.tint, in: Capsule())
            }
        }
    }
}

private struct AccountRemovingOverlay: View {
    @ObservedObject var store: ToolStore

    var body: some View {
        if store.accountRemoving != nil {
            ZStack {
                Color.black.opacity(0.08).ignoresSafeArea()
                ProgressView("正在移除账号…")
                    .padding(20)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
            }
        }
    }
}

/// Step 2 of Apple sign-in: a dedicated two-factor page with six digit boxes.
/// Submits automatically once six digits are entered.
struct VerificationStep: View {
    let account: String
    @Binding var code: String
    let busy: Bool
    let issue: String?
    var submitTitle = AppText.text("验证")
    /// False while iPadn is still asking Apple to send a code.
    var sent = true
    /// Asks Apple to send a new code; nil hides the button.
    var resend: (() -> Void)? = nil
    let submit: () -> Void
    var changeAccount: (() -> Void)? = nil
    @State private var showingHelp = false
    @State private var resendAvailableAt = Date().addingTimeInterval(30)
    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "lock.shield.fill").font(.system(size: 56)).foregroundStyle(.tint)
                .padding(.top, 12).accessibilityHidden(true)
            Text("双重认证").font(.title.weight(.bold))
            Text(sent ? "如“\(account)”的账号和密码正确，受信任设备会收到登录请求；在设备上点按「允许」后请输入显示的 6 位验证码。若未收到提示，请核对账号密码或在系统设置中手动获取验证码。"
                 : "正在请求 Apple 向“\(account)”的受信任设备发送验证码…")
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            VerificationCodeField(code: $code, disabled: busy) { _ in submit() }
                .padding(.vertical, 6)
            if busy {
                HStack(spacing: 8) { ProgressView(); Text("正在验证…").font(.subheadline).foregroundStyle(.secondary) }
            } else if let issue {
                Text(issue).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(action: submit) { Text(submitTitle).frame(maxWidth: .infinity) }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(busy || code.count != 6)
                .accessibilityIdentifier("apple.verification.submit")
            if let resend {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let wait = Int(resendAvailableAt.timeIntervalSince(context.date).rounded(.up))
                    Button(wait > 0 ? "重新发送验证码（\(wait) 秒）" : "重新发送验证码") {
                        resendAvailableAt = Date().addingTimeInterval(30)
                        resend()
                    }
                    .font(.subheadline).disabled(busy || !sent || wait > 0)
                    .accessibilityIdentifier("apple.verification.resend")
                }
            }
            Button("没有收到验证码？") { showingHelp = true }.font(.subheadline)
            if let changeAccount {
                Button("修改账号或密码", action: changeAccount).font(.subheadline).disabled(busy)
            }
        }
        .alert("获取验证码", isPresented: $showingHelp) {
            Button("好", role: .cancel) { }
        } message: {
            Text("验证码只会发到登录了这个 Apple 账户的 iPhone、iPad 或 Mac，不会发短信。\n1. 在那台设备上出现「Apple 账户登录请求」时点按「允许」。\n2. 没有出现时，可以在那台设备的「设置 › [你的姓名] › 登录与安全 › 获取验证码」中获取，同样可以用来验证。\n3. 仍然没有收到，点按「重新发送验证码」。频繁请求时 Apple 可能会暂时不发送，请稍候再试。\n\n获取免费应用时也需要验证，是因为 Apple 账户要求免费下载输入密码。可以在登录了该账户的设备上打开「设置 › 媒体与购买项目 › 密码设置」，关闭「免费下载」的「需要密码」（使用面容 ID 购买时没有这个选项）。")
        }
    }
}

/// Step 1 of Apple sign-in, App Store style.
struct LoginView: View {
    let initialAccountID: String?
    let onSignedIn: (() -> Void)?
    init(initialAccountID: String? = nil, onSignedIn: (() -> Void)? = nil) {
        self.initialAccountID = initialAccountID
        self.onSignedIn = onSignedIn
        _email = State(initialValue: initialAccountID ?? "")
    }
    @EnvironmentObject private var store: ToolStore
    @EnvironmentObject private var apple: AppleService
    @Environment(\.dismiss) private var dismiss
    @State private var email = ""
    @State private var password = ""
    @State private var code = ""
    @State private var busy = false
    @State private var verifying = false
    @State private var failure: String?
    @State private var loginTask: Task<Void, Never>?
    @FocusState private var focus: Field?
    private enum Field { case email, password }
    private var canSubmit: Bool {
        !busy && !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !password.isEmpty && (!verifying || code.count == 6)
    }
    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                if verifying {
                    VerificationStep(account: email.trimmingCharacters(in: .whitespacesAndNewlines), code: $code,
                                     busy: busy, issue: failure, submitTitle: AppText.text("验证并登录"), resend: resendCode, submit: submit,
                                     changeAccount: { verifying = false; code = ""; failure = nil; focus = .password })
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                } else {
                    credentials.transition(.move(edge: .leading).combined(with: .opacity))
                }
            }
            .animation(.compatibleSnappy, value: verifying)
            .frame(maxWidth: 460).padding(.horizontal, 24).padding(.vertical, 20)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color.clear.ignoresSafeArea())
        .navigationTitle("").navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(busy)
        .toolbar {
            if busy { ToolbarItem(placement: .compatibleTopBarTrailing) { Button("取消") { loginTask?.cancel() } } }
        }
        .onDisappear { loginTask?.cancel() }
    }

    private var credentials: some View {
        VStack(spacing: 22) {
            VStack(spacing: 10) {
                Image(systemName: "person.crop.circle.fill").font(.system(size: 64)).foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text(initialAccountID == nil ? "登录 Apple 账户" : "重新登录").font(.title.weight(.bold))
                Text(initialAccountID == nil ? "用于同步已购项目和下载你拥有许可的应用。"
                     : "当前登录已失效，请输入此账号现在使用的密码。")
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }.padding(.top, 12)
            VStack(spacing: 0) {
                TextField("邮箱或电话号码", text: $email)
                    .textContentType(.username).keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .focused($focus, equals: .email).submitLabel(.next).onSubmit { focus = .password }
                    .padding(.horizontal, 16).frame(minHeight: 50)
                Divider().padding(.leading, 16)
                SecureField("密码", text: $password).textContentType(.password)
                    .focused($focus, equals: .password).submitLabel(.go)
                    .onSubmit { if canSubmit { submit() } }
                    .padding(.horizontal, 16).frame(minHeight: 50)
            }
            .disabled(busy)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            if let failure {
                Label(failure, systemImage: "exclamationmark.circle.fill").font(.footnote).foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button(action: submit) {
                HStack(spacing: 8) {
                    if busy { ProgressView().tint(UX.onAccent) }
                    Text(busy ? "正在登录…" : "继续")
                }.frame(maxWidth: .infinity)
            }
            .buttonStyle(PrimaryButtonStyle()).disabled(!canSubmit)
            Label("你的账号信息仅保存在这台设备上。", systemImage: "lock.fill")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .onAppear { if email.isEmpty { focus = .email } else if password.isEmpty { focus = .password } }
    }

    /// Signing in again without a code makes Apple send a new one.
    private func resendCode() {
        guard !busy else { return }
        busy = true; failure = nil; code = ""
        loginTask = Task {
            defer { busy = false; loginTask = nil }
            do {
                try await apple.login(email: email, password: password, code: "", useCache: store.settings.useSignerCache)
                // Signed in without a code this time.
                password = ""; UX.success(); onSignedIn?(); dismiss()
            } catch AppleLoginError.verificationRequired {
                failure = nil
            } catch is CancellationError {
            } catch { failure = error.localizedDescription }
        }
    }

    private func submit() {
        guard canSubmit else { return }
        focus = nil; busy = true; failure = nil
        loginTask = Task {
            defer { busy = false; loginTask = nil }
            do {
                try await apple.login(email: email, password: password, code: verifying ? code : "", useCache: store.settings.useSignerCache)
                password = ""; code = ""; UX.success(); onSignedIn?(); dismiss()
            } catch AppleLoginError.verificationRequired {
                verifying = true; code = ""
            } catch is CancellationError {
                failure = AppText.text("登录已取消，可以重新尝试。")
            } catch {
                failure = error.localizedDescription
                code = ""
            }
        }
    }
}

/// Re-verification of the current account (no password), same two-factor page.
struct ExistingAccountVerificationView: View {
    /// When Apple last signed in without a code here. Asked again soon after,
    /// signing in silently evidently did not satisfy Apple: stop and ask for a code.
    @MainActor private static var lastSilentSignIn: Date?
    @EnvironmentObject private var store: ToolStore
    @EnvironmentObject private var apple: AppleService
    @Environment(\.dismiss) private var dismiss
    let accountID: String
    let onVerified: () -> Void
    @State private var code = ""
    @State private var busy = false
    @State private var issue: String?
    @State private var sent = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VerificationStep(account: accountID, code: $code, busy: busy, issue: issue,
                                 submitTitle: AppText.text("验证并继续"), sent: sent, resend: requestCode, submit: verify)
                    .frame(maxWidth: 460).padding(24).frame(maxWidth: .infinity)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) }
            }
            .task { requestCode() }
        }
    }

    /// Makes Apple send the code this page asks for. If Apple signs in without
    /// one, the action that needed verification simply continues.
    private func requestCode() {
        guard !busy else { return }
        busy = true; issue = nil; sent = false
        Task {
            defer { busy = false }
            do {
                if try await apple.requestVerificationCode(expectedID: accountID, useCache: store.settings.useSignerCache) {
                    sent = true
                } else if let last = Self.lastSilentSignIn, Date().timeIntervalSince(last) < 60 {
                    // Signed in, yet the store still wants verification: only a code helps.
                    Self.lastSilentSignIn = nil
                    sent = true
                    issue = AppText.text("Apple 仍要求验证此账号。请在登录了该账户的设备上打开「设置 › [你的姓名] › 登录与安全 › 获取验证码」，输入显示的验证码。")
                } else {
                    Self.lastSilentSignIn = Date()
                    UX.success(); onVerified(); dismiss()
                }
            } catch is CancellationError {
                issue = AppText.text("请求已取消，可以点按「重新发送验证码」"); sent = true
            } catch {
                issue = error.localizedDescription; sent = true
            }
        }
    }

    private func verify() {
        guard !busy, code.count == 6 else { return }
        busy = true; issue = nil
        Task {
            defer { busy = false }
            do {
                try await apple.verifyCurrentAccount(code: code, expectedID: accountID, useCache: store.settings.useSignerCache)
                code = ""; UX.success()
                onVerified()
                dismiss()
            } catch is CancellationError {
                issue = AppText.text("验证已取消，请重试")
            } catch {
                issue = error.localizedDescription
                code = ""
            }
        }
    }
}

// MARK: - 内置软件源开关（账号页本机应用上方）

private struct BuiltinSourceToggleRow: View {
    @EnvironmentObject private var store: ToolStore
    @State private var showingSettings = false

    var body: some View {
        HStack {
            Button { showingSettings = true } label: {
                Label("内置软件源", systemImage: "globe")
                    .font(.body.weight(.bold))
                Spacer()
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
            Toggle("", isOn: Binding(
                get: { store.settings.builtinSourceEnabled },
                set: { on in
                    store.settings.builtinSourceEnabled = on
                    store.sources.reloadBuiltin()
                    if on { Task { await store.sources.syncBuiltin() } }
                }
            ))
            .labelsHidden()
        }
        .sheet(isPresented: $showingSettings) {
            BuiltinSourceSettingsView()
        }
    }
}

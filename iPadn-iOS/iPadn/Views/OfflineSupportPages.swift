import SwiftUI
import UIKit

/// Bundled help pages. These pages are rendered natively and work without a network connection.
struct OfflineSupportPageView: View {
    let page: SupportPage

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                switch page {
                case .chineseReadme:
                    chineseOverview
                case .englishReadme:
                    englishOverview
                case .testFlightGuide:
                    testFlightGuide
                case .installGuide:
                    installGuide
                case .faq:
                    faq
                default:
                    EmptyView()
                }
            }
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(16)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(page.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func heading(_ title: String, _ detail: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.title3.weight(.bold))
            if let detail {
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private func paragraph(_ text: String) -> some View {
        Text(text).font(.body).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func bullet(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            paragraph(detail).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func panel<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14, content: content)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var chineseOverview: some View {
        Group {
            panel {
                heading("ipazs 使用说明", "当前版本功能与操作指南")
                paragraph("ipazs 支持 iPhone、iPad、Apple TV 与 Mac 商店内容查询，可搜索、获取、下载和管理你有权使用的应用及历史版本。当前版本要求 iOS / iPadOS 16.0 或更高版本。")
            }
            panel {
                heading("主要功能")
                bullet("搜索与发现", "按应用名称、App ID 或 App Store 链接搜索，可切换 177 个 Apple 商店地区及 iPhone、iPad、Apple TV、Mac 平台，并浏览免费榜、付费榜和畅销榜。")
                bullet("历史版本与关注", "查看版本号、发布日期、安装包大小和更新说明，选择旧版本下载；关注应用的新版本、降价、限免和下架动态。")
                bullet("下载管理", "支持暂停、继续、重试，显示速度与剩余时间；可设置仅 Wi‑Fi 下载和下载完成后自动安装。")
                bullet("已购项目与多账号", "同步账号曾获取的应用，支持搜索、多选批量下载、备份已下架应用，以及保存和切换多个 Apple 账号。")
                bullet("安装与本机应用", "提供一键安装、原生安装、本机证书和代理服务等方式；可查看本机应用并检查商店更新。")
                bullet("软件源与签名中心", "浏览订阅软件源；在签名中心管理 IPA、证书、描述文件、插件和 ZIP。")
                bullet("专业模式", "启用后可浏览和提取安装包内容、对比不同版本，并对合法获取的加密 IPA 执行本机 FairPlay 解密与校验。")
                bullet("其他功能", "支持 Mac PKG 下载、同一 Wi‑Fi 文件传输、多地区价格比较、小组件、快捷指令、应用锁和备份维护。")
            }
            panel {
                heading("开始使用")
                bullet("1. 获取安装包", "从 GitHub Releases 下载最新的 ipazs 未签名 IPA；签名工具或免费账号的 App ID 数量有限时，可选择 lite 精简版。")
                bullet("2. 签名并安装", "使用自己的签名工具或开发者证书签名，再安装到设备。ipazs 发布的 IPA 默认未签名。")
                bullet("3. 登录账号", "打开 ipazs，在「账号」中登录 Apple 账号；需要双重认证时，输入受信任设备上显示的验证码。")
                bullet("4. 下载应用", "在「搜索」中输入名称、App ID 或 App Store 链接，点击「获取」下载最新版本，或进入详情选择历史版本。")
                bullet("5. 管理下载", "在「下载」页查看任务，完成后按安装设置选择安装方式，也可以分享安装包。")
            }
            panel {
                heading("签名工具添加软件源")
                paragraph("SideStore、AltStore、Feather 等支持 AltStore 源的工具，可以添加以下地址安装和更新 ipazs：")
                paragraph("https://raw.githubusercontent.com/xiaoyun1995314/ipazs/main/altstore-source.json")
                paragraph("源文件会随正式发布更新，只列出本仓库 Releases 中的安装包。")
            }
            panel {
                heading("账号与数据安全")
                paragraph("账号信息保存在本机。验证码不会被保存；下载和解密的安装包不会上传到其他地方。备份文件只有在你主动导出时才会生成。请勿分享 Apple 账号令牌、配对文件或未脱敏诊断日志。")
            }
            panel {
                heading("使用提醒")
                paragraph("Apple 只允许下载账号拥有许可的应用。请仅下载你有权使用的应用和测试版本。TestFlight、签名和安装能力会受到 Apple 服务端策略、证书状态、设备配对及系统版本限制。")
            }
        }
    }

    private var englishOverview: some View {
        Group {
            panel {
                heading("ipazs User Guide", "Current features and instructions")
                paragraph("ipazs helps you search, download, install and manage App Store apps for iPhone, iPad, Apple TV and Mac. Requires iOS / iPadOS 16.0 or later.")
            }
            panel {
                heading("Key features")
                bullet("Search and Discover", "Search by app name, App ID or App Store URL. Switch storefronts and device platforms, and browse charts.")
                bullet("Version history and watchlist", "Review release dates, package sizes and release notes, download older versions, and follow app updates, price drops and availability.")
                bullet("Download manager", "Pause, resume and retry downloads, monitor speed and ETA, and configure Wi-Fi-only downloads or automatic installation.")
                bullet("Purchased apps and accounts", "Browse apps acquired by your account, batch-download or back up available items, and switch between saved Apple Accounts.")
                bullet("Installation and on-device apps", "Choose one-tap, native, local-certificate or proxy installation; inspect installed apps and check for updates.")
                bullet("Sources and Signing Center", "Browse app sources and manage IPAs, certificates, provisioning profiles, plugins and ZIP archives.")
                bullet("Pro mode", "Browse and extract package contents, compare versions, and locally decrypt and verify eligible FairPlay-protected IPAs.")
                bullet("More", "Download Mac PKG packages, transfer files over Wi-Fi, compare regional prices, and use widgets, Shortcuts, app lock and backup tools.")
            }
            panel {
                heading("Getting started")
                bullet("1. Get ipazs", "Download the latest unsigned IPA from GitHub Releases. A lite build is available when App ID limits are a concern.")
                bullet("2. Sign and install", "Sign the IPA with your own signing tool or developer certificate, then install it on your device.")
                bullet("3. Sign in", "Open Account and sign in with your Apple Account. Enter a verification code from a trusted device when requested.")
                bullet("4. Find an app", "Search by name, App ID or App Store URL. Tap Get for the latest version or choose an older version from its details.")
                bullet("5. Manage downloads", "Use Downloads to monitor tasks, then install or share completed packages.")
            }
            panel {
                heading("Your data")
                paragraph("Account information is stored on your device. Downloaded and decrypted packages are not uploaded. Backups are created only when you explicitly export them. Never share account tokens, pairing files or unredacted diagnostics.")
            }
            panel {
                heading("Important")
                paragraph("Apple only serves apps your account is licensed to download. TestFlight, signing and installation are subject to Apple's server policies, certificate status, device pairing and OS requirements.")
            }
        }
    }

    private var testFlightGuide: some View {
        Group {
            panel {
                heading("TestFlight 实验性功能")
                paragraph("TestFlight 是实验性功能，受 Apple 服务端接口、账号测试资格、网络与代理规则影响。建议优先使用备用或测试账号。不要分享配对文件、账号令牌或完整备份。")
            }
            panel {
                heading("使用步骤")
                bullet("1. 登录账号", "进入「账号 › TestFlight」，登录已加入相关测试的 Apple 账号。TestFlight 会话与 App Store 会话相互独立，首次使用可能需要单独认证。")
                bullet("2. 浏览测试项目", "列表分为「测试中」「平台不兼容」和「以往测试」。只有当前有效且账号有资格的 iOS / iPadOS 构建通常可以下载；过期或已移除的项目只读展示。")
                bullet("3. 下载与安装", "下载后可查看速度和剩余时间。带有 SINF 的测试包可在完成原生安装配对并连接 LocalDevVPN 后尝试直接安装，无需解密或重签。")
                bullet("4. 导出或解密", "也可分享测试包；开启专业模式后，可在「应用包」页查看或对符合条件的包执行本机解密。")
            }
            panel {
                heading("网络与诊断")
                bullet("切换连接方式", "在 TestFlight 页面打开「网络与诊断」，可尝试「跟随系统」「强制直连」或「强制代理」。")
                bullet("检查网络", "查看 DNS 路径和 Fake-IP 预检结果；如果加载失败或出现 401，可稍后重试，并复制脱敏诊断信息反馈。")
                bullet("问题反馈", "进入「关于 › 问题反馈」发送邮件。请说明设备型号、系统版本、操作步骤和错误提示，不要附带密码、令牌或未脱敏日志。")
            }
            panel {
                heading("功能限制")
                paragraph("已过期或已移除的测试项目通常只能查看，无法重新下载。是否可下载由 Apple 的测试资格和服务端状态决定，ipazs 无法绕过这些限制。")
            }
        }
    }

    private var installGuide: some View {
        Group {
            panel {
                heading("安装下载的应用")
                paragraph("下载完成后，在「下载」页打开对应任务并点击「安装」，按当前安装方式完成操作。网页安装方式需要在系统弹窗中确认；安装期间请保持 ipazs 打开。")
            }
            panel {
                heading("安装已签名 IPA")
                paragraph("如果 IPA 已由其他签名工具完成签名，通常不需要在 ipazs 中再次签名。可先导入「签名中心 › IPA项目」进行管理，再使用当前版本提供的安装入口，或通过分享菜单交给支持 IPA 安装的工具。")
                bullet("Ad Hoc 描述文件", "通常要求当前设备的 UDID 已包含在描述文件中。")
                bullet("开发者签名", "可能需要在设备上信任对应开发者，并满足系统的开发者模式等要求。")
                bullet("企业签名", "受证书有效期、撤销状态及系统信任策略影响。")
                bullet("覆盖安装", "还受 Bundle ID、签名身份及 iOS 系统规则限制；签名不匹配时不保证能够保留原应用数据。")
            }
            panel {
                heading("选择安装方式")
                bullet("一键安装", "无需额外配置，设备联网后按系统提示确认安装。")
                bullet("原生安装", "使用系统安装服务，App Store 可以识别并更新；也可覆盖 App Store 已安装的同一应用并保留数据。需要 LocalDevVPN 和设备配对。")
                bullet("本机证书", "适用于一键安装没有弹出安装窗口等情况。需创建证书、安装描述文件，并在系统设置中信任证书。")
                bullet("代理服务", "适用于已配置 Surge、Loon 等代理工具的用户，需要自己的清单服务地址和代理规则。")
            }
            panel {
                heading("原生安装准备")
                bullet("1. 安装 LocalDevVPN", "从 App Store 安装 LocalDevVPN。每次原生安装前，在 LocalDevVPN 中点「连接」。")
                bullet("2. 完成配对", "iOS / iPadOS 27 及更新版本可按安装设置中的引导在本机配对；iOS 17.4–26 需要先用电脑生成远程配对文件并导入 ipazs。")
                bullet("3. 检查连接", "回到 ipazs 点「检查连接」，确认连接正常后再安装。修改锁屏密码、还原系统或取消电脑信任后，可能需要重新配对。")
            }
            panel {
                heading("安装问题")
                bullet("没有出现安装窗口", "确认设备联网并允许系统弹窗；仍无反应时，可尝试「在 Safari 中安装」或改用本机证书方式。")
                bullet("提示已经安装", "一键安装、本机证书和代理服务不能覆盖 App Store 安装的同一应用。需要覆盖并保留数据时，请使用原生安装。")
                bullet("原生安装无法连接", "确认 LocalDevVPN 已连接、Wi‑Fi 已开启，并避免同时运行其他 VPN。配对文件失效时重新配对。")
            }
            panel {
                heading("自动安装")
                paragraph("可在「账号 › 设置 › 安装设置」开启下载完成后自动安装，并选择原生安装。请先完成配对并保持 LocalDevVPN 连接。后台任务仍受 iOS 系统限制；如果进程被系统终止，重新打开 ipazs 后会继续处理未完成任务。")
            }
        }
    }

    private var faq: some View {
        Group {
            panel {
                heading("常见问题")
                bullet("为什么某个应用或版本无法下载？", "Apple 只允许下载账号拥有许可的应用。版本也可能已下架或当前地区不可用。可尝试切换地区、版本或拥有该应用的账号。")
                bullet("找不到已下架的应用？", "可以尝试搜索 App ID；如果账号曾经获取过该应用，也可在「已购项目」中查找。")
                bullet("点击安装后没有反应？", "确认设备联网并在系统弹窗中点「安装」。没有弹窗时，可尝试「在 Safari 中安装」或在安装设置中改用本机证书。")
                bullet("提示已经安装，请删除后重试？", "网页安装通道不能覆盖 App Store 安装的同一应用。需要覆盖并保留数据时，请改用原生安装。原生安装也不能降级，也不能覆盖来自 TestFlight 或其他签名工具的应用。")
                bullet("为什么 App Store 显示云朵或不能更新？", "网页安装通道可能无法保留安装包内的购买记录。使用原生安装重新覆盖安装，通常可恢复 App Store 识别并保留数据。")
                bullet("原生安装为什么需要配对？", "原生安装使用系统安装服务，只接受已配对且受信任的连接。iOS 27 起可在设备上配对；iOS 17.4–26 需要电脑协助生成配对文件。")
                bullet("原生安装提示无法连接？", "先连接 LocalDevVPN 并保持 Wi‑Fi 开启，避免同时运行其他 VPN。配对文件失效时需要重新配对。")
                bullet("TestFlight 为什么要求重新登录或出现 401？", "TestFlight 使用独立会话，首次可能需要单独登录。可在 TestFlight 的「网络与诊断」中检查连接模式，并稍后重试。")
                bullet("下载卡在 100% 或重新开始？", "部分安装环境无法使用系统后台下载，ipazs 可能切换为应用内下载。请保持应用在前台；重新打开 ipazs 后可继续处理未完成任务。")
                bullet("如何导入已签名 IPA？", "进入「签名中心 › IPA项目」选择已签名的 .ipa 文件。导入管理不等于重新签名；安装时仍需满足证书、描述文件和设备要求。")
                bullet("如何反馈问题？", "进入「关于 › 问题反馈」即可打开邮件。请提供设备型号、iOS 版本、问题步骤和错误截图；不要发送 Apple 密码、验证码或账号令牌。")
            }
        }
    }

    
}

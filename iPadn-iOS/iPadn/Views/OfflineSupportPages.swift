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
                heading("ipazs 使用说明", "搜索、获取、管理应用与安装包的工具")
                paragraph("ipazs 支持 iPhone、iPad、Apple TV 与 Mac 商店内容查询。登录 Apple 账号后，可获取账号拥有许可的应用，并管理下载任务与本机安装包。")
            }
            panel {
                heading("主要功能")
                bullet("搜索与发现", "按应用名称、App ID 或 App Store 链接搜索；可切换商店地区和设备平台，并查看免费榜、付费榜与畅销榜。")
                bullet("历史版本", "查看应用历史版本、发布日期、安装包大小和更新说明，并选择需要的版本下载。")
                bullet("下载管理", "在下载页查看进度、速度与剩余时间；支持暂停、继续、重试、分享和安装。")
                bullet("已购项目", "同步账号曾获取的应用，查找或批量备份仍可下载的项目。")
                bullet("软件包管理", "开启专业模式后，可在应用包页面管理 IPA、查看包内文件，并对合法取得的加密包执行本机解密与校验。")
            }
            panel {
                heading("快速开始")
                bullet("1. 搜索应用", "在搜索页输入应用名称、App ID 或 App Store 链接。")
                bullet("2. 获取版本", "点击「获取」下载最新版本，或进入详情页从版本历史中选择旧版本。")
                bullet("3. 管理任务", "在「下载」页查看进度；下载完成后可安装或分享安装包。")
                bullet("4. 调整设置", "在「账号 › 设置」中管理下载、安装方式、商店地区和专业模式。")
            }
            panel {
                heading("使用提醒")
                paragraph("Apple 只允许下载账号拥有许可的应用。请仅下载你有权使用的应用和测试版本。账号信息保存在本机；不要分享账号令牌、配对文件或完整备份。")
            }
        }
    }

    private var englishOverview: some View {
        Group {
            panel {
                heading("ipazs User Guide", "Search, download and manage apps and packages")
                paragraph("ipazs helps you browse App Store content for iPhone, iPad, Apple TV and Mac. Sign in with your Apple Account to access apps your account is licensed to download.")
            }
            panel {
                heading("Key features")
                bullet("Search and Discover", "Search by app name, App ID or App Store URL. Switch storefronts and device platforms, and browse charts.")
                bullet("Version history", "Review available versions, release dates, package sizes and release notes before downloading.")
                bullet("Download manager", "Monitor progress, speed and remaining time. Pause, resume, retry, share or install completed downloads.")
                bullet("Purchased apps", "Find apps previously acquired by your account, including apps that are no longer listed.")
                bullet("Package management", "Pro mode adds local IPA management, package browsing, and on-device decryption and verification for packages you are authorized to access.")
            }
            panel {
                heading("Getting started")
                bullet("1. Find an app", "Enter its name, App ID or App Store URL on the Search tab.")
                bullet("2. Choose a version", "Tap Get for the latest version, or open the app details and choose an item in Version History.")
                bullet("3. Manage downloads", "Open Downloads to monitor tasks. Install or share a package when it finishes.")
                bullet("4. Configure ipazs", "Use Account › Settings to adjust downloads, installation methods, storefronts and Pro mode.")
            }
            panel {
                heading("Important")
                paragraph("Apple only serves apps your account is licensed to download. Use ipazs only with apps and beta builds you are authorized to access. Keep account tokens, pairing files and backups private.")
            }
        }
    }

    private var testFlightGuide: some View {
        Group {
            panel {
                heading("TestFlight 实验性功能")
                paragraph("TestFlight 功能受 Apple 服务端策略、账号测试资格、网络环境和设备配对状态影响。建议优先使用备用或测试账号体验。请勿分享配对文件、账号令牌或完整备份。")
            }
            panel {
                heading("使用步骤")
                bullet("1. 打开 TestFlight", "进入「账号 › TestFlight」，使用已加入相关测试的 Apple 账号登录。TestFlight 会话与 App Store 下载会话相互独立，首次使用时可能需要单独认证。")
                bullet("2. 浏览测试项目", "列表分为「测试中」「平台不兼容」和「以往测试」。只有当前有效且账号有资格的 iOS / iPadOS 构建通常可以下载。")
                bullet("3. 下载与安装", "下载后可查看速度和剩余时间。带有 SINF 的测试包可在完成原生安装配对并连接 LocalDevVPN 后尝试直接安装，无需解密或重签。")
                bullet("4. 导出或解密", "也可分享测试包；开启专业模式后，可在「应用包」页查看或对符合条件的包执行本机解密。")
            }
            panel {
                heading("遇到加载或登录问题")
                bullet("网络诊断", "在 TestFlight 页面打开「网络与诊断」，尝试「跟随系统」「强制直连」或「强制代理」，并检查 DNS / Fake-IP 预检结果。")
                bullet("反馈问题", "通过「关于 › 问题反馈」发送邮件。反馈时请说明设备型号、系统版本、操作步骤和错误提示；不要附带密码、令牌或未脱敏日志。")
            }
            panel {
                heading("限制说明")
                paragraph("已过期或已移除的测试项目通常只能查看，无法重新下载。是否可下载由 Apple 的测试资格和服务端状态决定，ipazs 无法绕过这些限制。")
            }
        }
    }

    private var installGuide: some View {
        Group {
            panel {
                heading("安装下载的应用")
                paragraph("下载完成后，在「下载」页打开对应任务并点击「安装」，按当前安装方式完成操作。网页安装方式需要在系统弹窗中确认；安装过程中请保持 ipazs 打开。")
            }
            panel {
                heading("安装已签名 IPA")
                paragraph("如果你已经从其他签名工具或可信来源获得签名完成的 IPA，可以直接导入 ipazs 后尝试安装，不需要在 ipazs 内再次签名。")
                bullet("1. 导入安装包", "进入「签名中心 › IPA项目」或当前版本提供的 IPA 导入入口，选择已经签名的 .ipa 文件。")
                bullet("2. 检查签名状态", "确认 IPA 已完成签名，且签名证书、描述文件和应用标识匹配；如果文件损坏、签名不完整或描述文件不适用于当前设备，系统可能拒绝安装。")
                bullet("3. 发起安装", "在导入后的 IPA 项目中使用安装操作（如果当前版本未提供直接安装入口，可先通过分享菜单交给支持 IPA 安装的工具处理）。")
                bullet("4. 首次打开", "根据签名类型，可能需要在系统设置中信任开发者，或满足相应的设备管理/开发者模式要求。")
            }
            panel {
                heading("已签名 IPA 的限制")
                bullet("证书与描述文件", "企业证书、个人开发者证书和 Ad Hoc 描述文件的适用范围不同；Ad Hoc 安装通常要求设备 UDID 已包含在描述文件中。")
                bullet("签名有效期", "证书或描述文件过期、被撤销，或设备不在允许范围内时，应用可能无法安装或启动。")
                bullet("覆盖安装", "覆盖安装是否成功取决于 Bundle ID、签名身份及系统规则；签名身份不一致时，可能需要先处理旧版本。")
            }
            panel {
                heading("选择安装方式")
                bullet("一键安装（推荐）", "无需额外配置，设备联网后按系统提示确认安装。")
                bullet("原生安装", "安装结果可被 App Store 识别，并可覆盖 App Store 已安装的同一应用、保留数据。需要 LocalDevVPN 和设备配对。")
                bullet("本机证书", "适用于一键安装没有弹出安装窗口等场景。需创建证书、安装描述文件，并在系统设置中信任证书。")
                bullet("代理服务", "适用于已配置 Surge、Loon 等代理工具的用户，需要自己的清单服务地址和代理规则。")
            }
            panel {
                heading("原生安装准备")
                bullet("1. 安装并连接 LocalDevVPN", "从 App Store 安装 LocalDevVPN。每次原生安装前，在 LocalDevVPN 中点「连接」。")
                bullet("2. 完成配对", "iOS / iPadOS 27 及更新版本可按安装设置中的引导在本机配对；iOS 17.4–26 需要先用电脑生成远程配对文件并导入 ipazs。")
                bullet("3. 检查连接", "回到 ipazs 点「检查连接」，确认连接正常后再安装。修改锁屏密码、还原系统或取消电脑信任后，可能需要重新配对。")
            }
            panel {
                heading("常见安装问题")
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
                bullet("点击安装后没有反应？", "确认设备联网并在系统弹窗中点「安装」。没有弹窗时，可尝试「在 Safari 中安装」或在安装设置中改用本机证书。")
                bullet("提示已经安装，请删除后重试？", "网页安装通道不能覆盖 App Store 安装的同一应用。请改用原生安装；但原生安装也不能降级，也不能覆盖来自 TestFlight 或其他签名工具的应用。")
                bullet("为什么 App Store 显示云朵或不能更新？", "网页安装通道可能无法保留安装包内的购买记录。使用原生安装重新覆盖安装，通常可恢复 App Store 识别并保留数据。")
                bullet("原生安装为什么需要配对？", "原生安装使用系统安装服务，只接受已配对且受信任的连接。iOS 27 之前需要电脑协助配对；较新系统可在设备上完成配对。")
                bullet("原生安装提示无法连接？", "先连接 LocalDevVPN 并保持 Wi‑Fi 开启。LocalDevVPN 不应与其他 VPN 同时运行；配对文件失效时需要重新配对。")
                bullet("TestFlight 为什么要求重新登录或出现 401？", "TestFlight 使用独立会话，首次可能需要单独登录。可在 TestFlight 的「网络与诊断」中检查连接模式，并稍后重试。")
                bullet("下载卡在 100% 或重新开始？", "部分安装环境无法使用系统后台下载，ipazs 可能切换为应用内下载。请保持应用在前台；更换签名后可在「设置 › 下载」尝试重新启用后台下载。")
                bullet("如何反馈问题？", "进入「关于 › 问题反馈」即可打开邮件。请提供设备型号、iOS 版本、问题步骤和错误截图；不要发送 Apple 密码、验证码或账号令牌。")
            }
        }
    }
}

## ipazs 2.7.2（Build 66）正式版

本次版本更新构建环境，使用 Xcode 26.6 与 iOS 26.5 SDK，使系统原生 SwiftUI / UIKit 组件在 iOS 26 及以上版本中可采用系统 Liquid Glass 外观。

### 系统外观与兼容性
- 使用 Xcode 26.6 / iOS 26.5 SDK 构建，允许系统原生组件按系统规则呈现 Liquid Glass 效果。
- 保留 iOS / iPadOS 16.0 最低部署版本，旧系统继续使用兼容外观。
- 不额外改动现有页面布局、业务功能及自定义组件样式。

**版本：** 2.7.2（Build 66）  
**系统要求：** iOS / iPadOS 16.0 或更高版本。  
**安装说明：** IPA 为未签名安装包，请使用自己的签名工具签名后安装。

---

## ipazs 2.6.11（Build 62）测试版

本次测试版本重点验证签名中心插件导入与注入识别修复。

### 签名中心插件
- 插件库导入支持 dylib、framework、so、bundle 类型。
- 插件导入成功后立即登记到插件列表，供签名页选择注入。
- 签名页按已登记插件及文件类型识别可注入项目，重点验证此前插件导入后列表为空的问题。

**版本：** 2.6.11（Build 62）  
**系统要求：** iOS / iPadOS 16.0 或更高版本。  
**安装说明：** IPA 为未签名安装包，请使用自己的签名工具签名后安装。

---

## ipazs 2.6.1（Build 61）

本次版本整合更新页主/备用下载与安装流程，并完善签名安装后的文件清理逻辑。

- 更新页同时提供主下载与备用下载入口，备用地址由訫云软件源按版本配置。
- 下载完成后可使用已下载的新版本 IPA，继续执行证书签名与一键安装流程。
- 保留下载重试与 SHA-256 完整性校验，并在确认新版本安装完成后清理临时安装包。
- 完善多层 App / Extension 的描述文件匹配与嵌入处理。

**版本：** 2.6.1（Build 61）  
**系统要求：** iOS / iPadOS 16.0 或更高版本。  
**安装说明：** IPA 为未签名安装包，请使用自己的签名工具签名后安装。

---

## ipazs 2.6.0 (Build 60)

This release finalizes the direct GitHub Release download flow for in-app updates.

- Uses the matching GitHub Release IPA asset URL when a newer version is detected, without third-party proxy routes.
- Retains SHA-256 integrity verification, download retries and failure feedback before installation.

**Version:** 2.6.0 (Build 60)  
**Requirements:** iOS / iPadOS 16.0 or later.  
**Installation:** The IPA is unsigned. Sign it with your own signing tool before installing.

---

## ipazs 2.6.0（Build 60）

本次正式版完善 APP 内版本更新下载流程，统一使用 GitHub Release 原始下载直链。

- 检测到新版后，直接获取对应 GitHub Release IPA 下载直链，不再尝试第三方代理地址。
- 保留 SHA256 文件完整性校验、下载重试和错误提示，下载完成后再进入安装流程。

**版本：** 2.6.0（Build 60）  
**系统要求：** iOS / iPadOS 16.0 或更高版本。  
**安装说明：** IPA 为未签名安装包，请使用自己的签名工具签名后安装。

---

## ipazs 2.5.6 (Build 55)

This release improves the in-app administrator entry for 訫云 software source and cleans up duplicate project links.

- Renames the app's administrator entry to **【后台-管理】** and adds a dedicated password gate with a persistent authorized state until logout or password change.
- Opens the management page inside ipazs, retaining back, refresh and logout controls while removing the external-browser launch control.
- Refines the administrator verification screen with a glass-material card and clearer administrator-only labeling.
- Removes duplicate GitHub repository and license links from the Project Links section while retaining the source repository and GPL-2.0-or-later license under Open Source Information.
- Removes the obsolete English README page route from the About section.

**Version:** 2.5.6 (Build 55)  
**Requirements:** iOS / iPadOS 16.0 or later.  
**Installation:** The IPA is unsigned. Sign it with your own signing tool before installing.

---

## ipazs 2.5.6（Build 55）

本次版本完善訫云软件源后台管理入口与关于页项目链接，优化 APP 内后台访问体验。

### 后台管理
- APP 后台入口统一为「【后台-管理】」，增加独立入口密码验证；验证状态持久保存，主动退出或入口密码变更后需重新验证。
- 后台管理页面直接在 APP 内打开，保留返回、刷新和退出登录操作，不再显示外部浏览器打开入口。
- 优化后台验证页布局与视觉样式，采用玻璃材质卡片和管理员专用入口提示。

### 关于页
- 移除「项目链接」区域重复的 GitHub 项目主页与开源许可证入口，保留「开源信息」中的项目源码及 GPL-2.0-or-later 协议信息。
- 清理关于页中已移除的英文 README 页面入口。

**版本：** 2.5.6（Build 55）  
**系统要求：** iOS / iPadOS 16.0 或更高版本。  
**安装说明：** IPA 为未签名安装包，请使用自己的签名工具签名后安装。

---

## ipazs 2.5.5 (Build 54)

This release improves App Store browsing, category search, the Today content area and package-import management.

- Refines the App Store page and category layout, including icon-to-label spacing.
- Adds search within app and game categories.
- Adjusts the Today content area to avoid disrupting normal browsing.
- Adds a source-code origin note to the About page.
- Improves import management for IPA files, plugins, certificates, provisioning profiles and ZIP archives.

**Version:** 2.5.5 (Build 54)  
**Requirements:** iOS / iPadOS 16.0 or later.  
**Installation:** The IPA is unsigned. Sign it with your own signing tool before installing.

---

## ipazs 2.5.5（Build 54）

本次版本优化 App Store 页面与分类浏览体验，并完善安装包导入管理。

- 优化 App Store 页面结构与类目浏览布局，调整图标和文字之间的间距。
- 增加应用、游戏类目内搜索。
- 调整 Today 内容区，避免异常加载影响正常浏览。
- 关于页增加项目源码来源标注。
- 完善 IPA、插件、证书、描述文件及 ZIP 压缩包导入管理体验。

**版本：** 2.5.5（Build 54）  
**系统要求：** iOS / iPadOS 16.0 或更高版本。  
**安装说明：** IPA 为未签名安装包，请使用自己的签名工具签名后安装。

---

## ipazs 2.5.4 (Build 53)

This release fixes the in-app updater getting stuck at 0% when a download server does not provide the total file size, and improves fallback timing for unresponsive routes.

- Displays an indeterminate receiving state when the total download size is unknown.
- Reduces the per-request timeout from 90 to 30 seconds so the updater can try a fallback route sooner.

**Version:** 2.5.4 (Build 53)  
**Requirements:** iOS / iPadOS 16.0 or later.  
**Installation:** The IPA is unsigned. Sign it with your own signing tool before installing.

---

## ipazs 2.5.4（Build 53）

本次版本修复 ipazs 内置更新下载卡在 0% 的问题，并优化异常线路的切换速度。

- 下载服务器不提供文件总大小时，显示动态接收状态，不再一直停留在 0%。
- 单次下载请求超时从 90 秒缩短至 30 秒，让异常线路更快尝试备用线路。

**版本：** 2.5.4（Build 53）  
**系统要求：** iOS / iPadOS 16.0 或更高版本。  
**安装说明：** IPA 为未签名安装包，请使用自己的签名工具签名后安装。

---

## ipazs 2.5.3 (Build 52)

This release consolidates the signature-center improvements, IPA import handling, plugin extraction and software-source region display updates, with continued stability fixes.

**Version:** 2.5.3 (Build 52)  
- Clarified certificate and provisioning-profile import guidance in Signing Center.  
**Requirements:** iOS / iPadOS 16.0 or later.  
**Installation:** The IPA is unsigned. Sign it with your own signing tool before installing.

---

## ipazs 2.5.3（Build 52）

本次正式版本整合签名中心、IPA 导入处理、插件提取及软件源地区展示等优化，并继续完善稳定性。

**版本：** 2.5.3（Build 52）  
- 优化签名中心证书与描述文件导入提示。  
**系统要求：** iOS / iPadOS 16.0 或更高版本。  
**安装说明：** IPA 为未签名安装包，请使用自己的签名工具签名后安装。

---

## ipazs 2.4.8 (Build 48)

This update improves third-party software-source icon loading with persistent on-device caching.

### Icon loading and cache improvements
- Stores downloaded source icons in the app's cache directory so previously viewed icons can appear immediately on subsequent visits.
- Revalidates cached icons conditionally every 12 hours; updated server images replace the cached copy automatically.
- Keeps the previous icon when the network is unavailable, avoiding blank icons during transient failures.
- Adds cache-size cleanup and thumbnail decoding optimizations.

**Version:** 2.4.8 (Build 48)  
**Requirements:** iOS / iPadOS 16.0 or later.  
**Installation:** The IPA is unsigned. Sign it with your own signing tool before installing.

---

## ipazs 2.4.8（Build 48）

本次更新优化第三方软件源图标加载与缓存体验。

### 图标加载与缓存优化
- 将已下载的软件源图标保存到本地缓存目录，再次进入时优先立即显示缓存图标。
- 默认每 12 小时进行一次条件请求校验；服务器图标更新后自动替换本地缓存。
- 网络暂时不可用时保留旧图标，避免图标空白。
- 增加缓存容量清理与缩略图解码优化。

**版本：** 2.4.8（Build 48）  
**系统要求：** iOS / iPadOS 16.0 或更高版本。  
**安装说明：** IPA 为未签名安装包，请使用自己的签名工具签名后安装。

---

## ipazs 2.4.7 (Build 47)

This update separates announcements displayed in the ipazs app from announcements on the 訫云 software-source homepage. Each can now be managed independently.

### Independent announcement management
- The app reads its own APP announcement configuration; the software-source homepage retains its separate homepage announcement configuration.
- The admin panel manages each announcement independently, including enable/disable, content, text color, rainbow text, scrolling speed and scheduled display.
- Existing homepage announcement behavior and configuration are preserved.

**Version:** 2.4.7 (Build 47)  
**Requirements:** iOS / iPadOS 16.0 or later.  
**Installation:** The IPA is unsigned. Sign it with your own signing tool before installing.

---

## ipazs 2.4.7（Build 47）

本次更新将 ipazs APP 公告与訫云软件源主页公告分开管理，两边可以独立设置。

### 📢 公告独立管理
- APP 读取独立的 APP 公告配置；訫云软件源主页继续使用独立的主页公告配置。
- 后台分别管理两套公告，包括启用开关、公告内容、文字颜色、彩虹文字、滚动速度及定时显示。
- 保留原有主页公告配置与显示方式，不影响主页现有公告。

**版本：** 2.4.7（Build 47）  
**系统要求：** iOS / iPadOS 16.0 或更高版本。  
**安装说明：** IPA 为未签名安装包，请使用自己的签名工具签名后安装。

---

## ipazs 2.4.6 (Build 46)

This update fixes a page-position shift that could occur during Apple Account sign-in and two-factor authentication, keeping layouts and safe-area positioning stable before and after login while preserving existing backgrounds and features.

### Login layout fix
- Fixes the whole page shifting downward when the two-factor authentication prompt appears during Apple Account sign-in.
- Fixes content and safe-area positioning issues on some pages after sign-in.
- Prevents the global wallpaper container hierarchy from affecting page layout, without changing existing page backgrounds, navigation or other app behavior.

**Version:** 2.4.6 (Build 46)  
**Requirements:** iOS / iPadOS 16.0 or later.  
**Installation:** The IPA is unsigned. Sign it with your own signing tool before installing.

---

## ipazs 2.4.6（Build 46）

本次更新修复 Apple ID 登录及双重验证过程中可能出现的页面整体下移问题，稳定登录前后页面布局与安全区表现；保留现有背景显示和其他功能。

### 🔧 登录布局修复
- 修复 Apple ID 登录后进入双重验证时，弹窗出现瞬间页面整体向下偏移的问题。
- 修复登录完成后部分页面安全区与内容位置异常的问题，避免页面因全局背景容器层级影响布局。
- 保留原有页面背景、导航与交互功能，不改变其他业务逻辑。

**版本：** 2.4.6（Build 46）  
**系统要求：** iOS / iPadOS 16.0 或更高版本。  
**安装说明：** IPA 为未签名安装包，请使用自己的签名工具签名后安装。

---

## ipazs 2.4.5

本次版本重点恢复全局背景图，并优化 ipazs 自身更新包的下载完整性。

### 🎨 全局背景图恢复

- 恢复全屏共享背景图，在发现页及其他主要页面保持一致显示。
- 保留原有页面布局与卡片可读性，避免背景图覆盖交互内容。

### ⬇️ 更新包下载优化

- ipazs 自身更新包下载增加备用线路选择。
- 当 GitHub Release 资产提供 SHA-256 摘要时，下载完成后校验文件完整性；摘要不匹配的文件会被拒绝，不会作为更新包使用。
- 版本号升级至 **2.4.5**，Build **45**。

安装包为未签名 IPA，请使用自己的签名工具签名后安装。

---

## ipazs 2.4.0

本次 **v2.4.0** 重点新增「发现软件」第三方软件源体系，并修复底部标签栏与源链接体验。安装包均未签名，请使用自用签名工具签名后安装。

### 🆕 发现软件与第三方软件源

- **新增「发现软件」页**：底部标签新增「发现」，聚合展示所有已同步软件源的应用，支持全局搜索单个源浏览。
- **第三方软件源管理**：可添加 AltStore / SideStore 格式的 `appstore.json` 软件源，自动拉取源内应用；支持单个源刷新、删除与全量同步。
- **内置软件源置顶**：「账号」页「本机应用」上方新增内置软件源开关，内置源在发现页置顶显示，开启后自动同步；可在设置页修改地址、随时开启 / 关闭，关闭再开启自动重新同步。
- **源链接类型识别**：`.ipa` 直链显示「下载」直接入队；网页 / 网盘 / `nsk-sign://web?url=` 等链接显示「访问」，在 App 内 WKWebView 浏览器打开，不再跳出应用。
- **聚合应用列表与图标**：发现页列出所有已同步源的应用，网络图标加载增加浏览器 UA，解决第三方图床被拒导致的图标空白。

### 🔧 底部标签栏与交互修复

- **底部五标签**：搜索 / 发现 / 下载 / 应用包 / 账号，统一显示 SF 系统图标；「已购」移至搜索页「中国 / iOS」筛选条右侧胶囊入口。
- **修复标签点击错位**：修正标签顺序解析表，点「发现」「应用包」不再误跳至下载页。
- **内置源重开恢复**：关闭再开启保留图标与应用缓存并自动重拉，统计订阅 / 已同步数纳入内置源。

### 📦 安装包与签名源

- `ipazs-full-2.4.0.ipa`：标准版，含实时活动（灵动岛、锁屏进度）与桌面小组件扩展，签名需要 2 个 App ID。
- `ipazs-lite-2.4.0.ipa`：精简版，移除扩展，只需 1 个 App ID；不提供实时活动或小组件，其他功能完全一致。
- SideStore、AltStore、Feather 等签名工具可添加源：`https://raw.githubusercontent.com/xiaoyun1995314/ipazs/main/altstore-source.json`。

---

## ipazs 2.3.5

**目录 / Contents**：[简体中文](#-核心修复与优化) · [TestFlight 说明与免责](#-testflight-实验性说明与免责声明) · [TestFlight Notice](#testflight-experimental-notice--disclaimer)

本次为 **v2.3.5** 稳定性修复与体验升级版：根治 **iOS 16.0–16.2 强链接符号闪退**、**iOS 27.2 beta 2 历史版本加载闪退** 与 **iPadOS 全屏/专业模式导航栏异常**；**TestFlight 现支持切换下载 Apple TV 等多平台测试包**并统一展示单色客户端标识，同时修复大型/多变体游戏误报「产物校验失败，已清理」及详情页顶部虚化异常；在「设置 › 外观与图标」开放**自定义全部 177 个 Apple 商店地区**（支持搜索筛选、勾选、拖拽排序与国旗展示）；并修复 FairPlay 高熵插件误拒、登录 `5020`/2FA 提示、未购免费应用首次获取旧版报错与「应用包」批量导入打断问题。安装包均未签名，请使用自用签名工具签名后安装。

### 🔧 核心修复与优化

- **修复 iOS 16/27 闪退与 iPadOS 专业模式导航异常**
  - 移除强链接 iOS 17+/18+ 的 `UnevenRoundedRectangle` 与全部 `.onGeometryChange` 调用，改用向后兼容路径与几何读取实现，根治 iOS 16.0 / 16.0.2 / 16.2 打开界面或卡片时因动态符号缺失导致的闪退。
  - 修复 iOS 27.2 beta 2 在应用详情页加载历史版本时偶发崩溃的问题（修正版本行布局优先级与骨架屏几何回调防抖阈值）。
  - 修复 iPadOS 全屏及开启「专业模式」后导航栏切换错乱、标题丢失与工具栏按钮跨标签泄露的问题，改为按当前活动标签隔离独立导航栈。
- **TestFlight 支持 Apple TV 多平台下载、校验修复与顶部优化**
  - TestFlight 详情页新增多平台切换（如 `iOS` / `Apple TV`），支持直接下载 Apple TV（tvOS）测试包，并与同一应用的 iOS 测试包独立索引、互不覆盖。
  - 在「下载」「应用包」「存储空间」「包体详情」「解密详情」等全应用页面为 Apple TV 等非 iPhone 包并列展示单色客户端图标（紧邻单色 TestFlight 图标）；点击 TestFlight 任务与安装包详情均可查看来源、客户端与对应最低系统版本（如 `tvOS`）；Apple TV 测试包下载后与常规商店包一致不显示「安装」按钮且不触发自动安装。
  - 修复 TestFlight 下载大型/多变体游戏（如多架构或超大二进制包）误报「产物校验失败，已清理」的问题：改用流式读取 Mach-O 头部前缀并兼容 FAT 32/64 位架构 `cryptid` 校验，修正替换 SINF 计数与完整变体（`packages.full`）筛选逻辑。
  - 修复进入 TestFlight 应用详情页时顶部状态栏与封面衔接处出现浅色虚化断层的显示异常，改用不透明模糊与导航栏原生外观平滑衔接。
- **设置开放自定义 177 个商店地区（支持搜索筛选与排序）**
  - 在「设置 › 外观与图标 › 商店地区」开放自定义管理搜索页显示的地区列表，覆盖全部 **177** 个 Apple App Store 商店地区（补齐 `AF`、`LI`）。
  - 支持按中文名称、英文名称或 ISO‑2 地区代码实时搜索筛选（精确匹配代码优先置顶）、点击勾选、拖拽排序、国旗与代码同屏展示及一键「恢复默认」（至少保留 1 个地区）。
- **修复 FairPlay 解密误拒、首次获取旧版报错与批量导入体验**
  - 修复专业模式本机 FairPlay 解密部分高熵插件二进制（如 `_codecs_cn`）时被误判校验失败的问题，补充基于解码后指令特征的放行校验。
  - 完善 App Store 登录诊断与错误文案：记录 `SAPSigner` 失败阶段详情，修正 `5020` 与双重认证提示文案，避免误导。
  - 修复未获取过的免费应用首次「获取」并加载历史版本时因 Apple 许可延迟偶发失败的问题（获取许可后自动清理旧缓存并执行短退避重试）。
  - 修复「应用包」批量导入多个 IPA 时中途自动跳进详情页打断队列的问题，新增实时导入计数（`正在添加安装包（已完成/总数）`）、批量完成提示与可关闭错误横幅。

---

### 📢 反馈说明

- **GitHub Issues 仅保留只读归档**：使用问题、排障与 Bug 反馈请在 GitHub Issues 提交。

### ⚠️ TestFlight 实验性说明与免责声明

- **实验性功能提醒**：TestFlight 下载与原生安装为 `v2.3.x` 系列推出的**实验性功能**，受 Apple 服务端策略、账号当前有效 Beta 资格、本地网络/代理与本机配对影响，建议先使用备用 Apple 账号体验，勿分享配对文件、令牌或完整备份；详细用法与排障指南见 [README — TestFlight 实验性新功能](README.md#testflight-实验性新功能)。
- **免责声明**：ipazs 基于 [GPL-2.0-or-later](LICENSE) 开源，仅限个人合法备份、授权测试与技术研究，与 Apple Inc. 无关；因使用本工具带来的账号风控或数据风险由使用者自行承担。

### 📦 安装包与签名源

- `iPadn-2.3.5-unsigned.ipa`：标准版，含实时活动（灵动岛、锁屏进度）与桌面小组件扩展，签名需要 2 个 App ID。
- `iPadn-2.3.5-lite-unsigned.ipa`：精简版，移除扩展，只需 1 个 App ID；不提供实时活动或小组件，其他功能完全一致。
- SideStore、AltStore、Feather 等签名工具可添加源：`https://raw.githubusercontent.com/xiaoyun1995314/ipazs/main/altstore-source.json`。

更早版本的更新内容见 [Releases](https://github.com/xiaoyun1995314/ipazs/releases)。

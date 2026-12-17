import SwiftUI

/// 软件源聚合搜索：只搜索已添加及内置软件源中同步到的应用。
struct SourceSearchView: View {
    @ObservedObject var sources: SourceManager
    @State private var searchText = ""
    @State private var browsing: BrowserLink?

    private var filteredApps: [SourceApp] {
        let term = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let apps = sources.allApps
        guard !term.isEmpty else { return apps }
        return apps.filter { app in
            [app.name, app.bundleID, app.developer, app.subtitle, app.description]
                .joined(separator: " ")
                .lowercased()
                .contains(term)
        }
    }

    var body: some View {
        List {
            Section {
                SearchInput(text: $searchText, placeholder: "应用名称、Bundle ID 或开发者", capsule: true)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 8, trailing: 0))
                HStack(spacing: 6) {
                    Text("搜索范围：已添加和内置软件源")
                    Spacer()
                    if !sources.syncing.isEmpty { ProgressView().controlSize(.small) }
                    Text("\(filteredApps.count) 个结果")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .listRowBackground(Color.clear)
            }

            if filteredApps.isEmpty {
                Section {
                    if sources.allApps.isEmpty {
                        EmptyState(
                            title: "暂无软件源应用",
                            message: "请先添加软件源，或等待软件源同步完成。",
                            symbol: "square.stack.3d.up"
                        )
                    } else {
                        EmptyState(
                            title: "没有匹配的应用",
                            message: "试试应用名称、Bundle ID 或开发者名称。",
                            symbol: "magnifyingglass"
                        )
                    }
                }
                .listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(filteredApps, id: \.rowID) { app in
                        Button {
                            open(app)
                        } label: {
                            HStack(spacing: 12) {
                                AppIcon(url: app.iconURL, size: 52)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(app.name.isEmpty ? app.bundleID : app.name)
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(2)
                                    if !app.developer.isEmpty {
                                        Text(app.developer)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    HStack(spacing: 6) {
                                        if !app.version.isEmpty { Text("v\(app.version)") }
                                        if app.size > 0 { Text(app.size.byteLabel) }
                                        Text(app.sourceTitle).foregroundStyle(.tertiary)
                                    }
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                }
                                Spacer(minLength: 8)
                                VStack(spacing: 2) {
                                    Image(systemName: app.linkKind == .directIPA ? "arrow.down.circle.fill" : "globe")
                                        .font(.title3)
                                        .foregroundStyle(.tint)
                                    Text(app.linkKind == .directIPA ? "下载" : "访问")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("软件源应用")
                }
            }
        }
        .toolPage()
        .navigationTitle("软件源搜索")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $browsing) { link in
            WebBrowserView(url: link.url)
        }
        .task {
            if sources.allApps.isEmpty && sources.syncing.isEmpty {
                await sources.syncAll()
            }
        }
    }

    private func open(_ app: SourceApp) {
        switch app.linkKind {
        case .directIPA:
            sources.enqueue(app)
        case .webpage:
            if let url = app.resolvedWebURL {
                browsing = BrowserLink(url: url)
            }
        }
    }
}

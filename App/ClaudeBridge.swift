import Foundation
import Security
import SwiftUI
import UIKit

/// The link to the Claude bridge (`https://<project>.supabase.co/functions/v1/horme/<key>`), kept in the Keychain
/// because the key in it grants access to the data.
enum BridgeLink {
    private static let service = HormeID.base + ".bridge"

    static func load() -> String? {
        var item: CFTypeRef?
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func save(_ link: String) -> Bool {
        delete()
        let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                   kSecValueData as String: Data(link.utf8),
                                   kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func delete() {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service] as CFDictionary)
    }

    /// Accepts the base link with or without a trailing /sync or /mcp.
    static func normalized(_ text: String) -> String? {
        var link = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for suffix in ["/sync", "/mcp", "/"] where link.hasSuffix(suffix) { link.removeLast(suffix.count) }
        guard let url = URL(string: link), url.scheme == "https", url.host != nil,
              url.pathComponents.contains("horme"), url.lastPathComponent.count >= 24 else { return nil }
        return link
    }
}

enum BridgeError: LocalizedError {
    case status(Int), invalidLink, invite, ownerKey
    var errorDescription: String? {
        switch self {
        case .invite: return "招待コードが違うか、もう使われています。もらったコードをもう一度確かめてください。"
        case .ownerKey: return "このキーはアプリからは再発行できません。"
        case .status(404): return "連携先が見つかりません。URLが正しいか確認してください。"
        case .status(let code): return "連携先がエラーを返しました（\(code)）。少し待ってからもう一度試してください。"
        case .invalidLink: return "連携URLの形が違います。設定手順にある https://…/horme/… のURLを貼ってください。"
        }
    }
}

/// The bridge server behind the full edition: an invite code is traded there for a key of one's own, and a
/// guest's key can be traded for a new one.
enum BridgeServer {
    static let base = "https://vdufjfnhgkocccueqaws.supabase.co/functions/v1/horme"

    /// What a key comes with: the link the app syncs through, and the two ways to give it to a connector.
    struct Links: Decodable, Equatable {
        var key: String
        var link: String
        /// The connector URL with no key in it, for clients that take the key as an API key.
        var mcp: String
        /// The connector URL with the key in it (claude.ai's custom connectors).
        var connector: String
    }

    static func join(code: String) async throws -> Links {
        try await post(base + "/join", body: ["code": code], notFound: .invite)
    }

    static func rotate(link: String) async throws -> Links {
        try await post(link + "/rotate", body: [:], notFound: .status(404))
    }

    private static func post(_ address: String, body: [String: String], notFound: BridgeError) async throws -> Links {
        guard let url = URL(string: address) else { throw BridgeError.invalidLink }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await URLSession.shared.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200: return try JSONDecoder().decode(Links.self, from: data)
        case 404: throw notFound
        case 403: throw BridgeError.ownerKey
        case let status: throw BridgeError.status(status)
        }
    }

    /// The key at the end of a link, and the connector URL without it.
    static func key(in link: String) -> String? { URL(string: link)?.lastPathComponent }
    static func keylessMCP(for link: String) -> String? {
        URL(string: link).map { $0.deletingLastPathComponent().appendingPathComponent("mcp").absoluteString }
    }
}

/// Sends every local record and gets back the merged set. Data is small, so there is no change tracking.
struct BridgeTransport {
    func synchronize(link: String, records: [SyncRecord]) async throws -> [SyncRecord] {
        guard let url = URL(string: link + "/sync") else { throw BridgeError.invalidLink }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["records": records])
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw BridgeError.status(status) }
        struct Reply: Decodable { var records: [SyncRecord] }
        // Validate each record the same way as one from iCloud before it can touch local data.
        return try JSONDecoder().decode(Reply.self, from: data).records.map { record in
            try SyncRecord.decode(record.encoded(), expectedID: record.id)
        }
    }
}

@MainActor
struct ClaudeBridgeSection: View {
    @EnvironmentObject private var store: TaskStore
    @State private var code = ""
    @State private var link = ""
    @State private var connecting = false
    @State private var showLinkField = false
    @State private var confirmDisconnect = false
    @State private var confirmRotate = false
    @State private var copied: String?

    var body: some View {
        Section {
            if store.bridgeOn {
                LabeledContent("状態", value: store.isBridgeSyncing ? "同期中…" : store.bridgeSyncedAt.map {
                    "\($0.formatted(date: .omitted, time: .shortened))に同期"
                } ?? "未同期")
                if let error = store.bridgeError { Text(error).font(.caption).foregroundStyle(.red) }
                Button("今すぐ同期", systemImage: "arrow.triangle.2.circlepath") { Task { await store.synchronizeBridge() } }
                    .disabled(store.isBridgeSyncing)
                if let link = BridgeLink.load() {
                    copyRow("コネクタ用URL（claude.ai）", value: link + "/mcp", id: "connector")
                    if let mcp = BridgeServer.keylessMCP(for: link) { copyRow("MCPのURL（APIキー方式）", value: mcp, id: "mcp") }
                    if let key = BridgeServer.key(in: link) { copyRow("APIキー", value: key, shown: masked(key), id: "key") }
                }
                Button(connecting ? "再発行中…" : "APIキーを再発行", systemImage: "key") { confirmRotate = true }
                    .disabled(connecting)
                Button("連携を解除", role: .destructive) { confirmDisconnect = true }
            } else {
                TextField("招待コード（例 AB3K-7Q2M）", text: $code)
                    .textInputAutocapitalization(.characters).autocorrectionDisabled()
                    .accessibilityIdentifier("bridgeInviteCode")
                Button(connecting ? "接続中…" : "APIキーを発行して連携を始める") {
                    connecting = true
                    Task { if await store.joinBridge(code: code) { code = "" }; connecting = false }
                }
                .disabled(connecting || code.filter { $0.isLetter || $0.isNumber }.count < 6)
                if showLinkField {
                    TextField("連携URL（https://…/horme/…）", text: $link)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    Button(connecting ? "接続中…" : "URLで接続する") {
                        connecting = true
                        Task { if await store.connectBridge(link) { link = "" }; connecting = false }
                    }.disabled(connecting || BridgeLink.normalized(link) == nil)
                } else {
                    Button("連携URLを持っている場合") { showLinkField = true }.font(.footnote)
                }
                if let error = store.bridgeError { Text(error).font(.caption).foregroundStyle(.red) }
            }
        } header: { Text("Claudeとの連携") }
        footer: {
            Text(store.bridgeOn
                 ? "claude.aiには「コネクタ用URL」を、APIキーを別に入れるアプリには「MCPのURL」と「APIキー」を登録します。キーは人に渡さないでください。漏れたときは再発行すると、古いキーは使えなくなります。"
                 : "もらった招待コードを入れると、あなた専用のキーが発行されて連携が始まります。Claudeがタスク・ルーティン・ボードを読み書きできるようになり、データはSupabaseにも置かれます。")
        }
        .confirmationDialog("Claudeとの連携を解除しますか？", isPresented: $confirmDisconnect, titleVisibility: .visible) {
            Button("解除する", role: .destructive) { store.disconnectBridge() }
        } message: { Text("この端末からSupabaseへの同期を止めます。Supabaseのデータとこの端末のデータはどちらも残ります。") }
        .confirmationDialog("APIキーを再発行しますか？", isPresented: $confirmRotate, titleVisibility: .visible) {
            Button("再発行する", role: .destructive) {
                connecting = true
                Task { await store.rotateBridgeKey(); connecting = false }
            }
        } message: { Text("今のAPIキーはすぐ使えなくなります。Claudeやほかのアプリに登録したURLとキーも、新しいものに入れ替えてください。") }
    }

    private func copyRow(_ title: String, value: String, shown: String? = nil, id: String) -> some View {
        Button {
            UIPasteboard.general.string = value
            copied = id
            Task { try? await Task.sleep(for: .seconds(1.5)); if copied == id { copied = nil } }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(.primary)
                    Text(shown ?? value).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                Image(systemName: copied == id ? "checkmark" : "doc.on.doc").foregroundStyle(Palette.accent)
            }
        }
        .accessibilityHint("コピーします")
    }

    private func masked(_ key: String) -> String {
        key.count > 10 ? "\(key.prefix(4))••••••••\(key.suffix(4))" : "••••"
    }
}

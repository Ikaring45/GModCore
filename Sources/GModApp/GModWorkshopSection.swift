import Foundation
import SwiftUI
import GModEngine

@MainActor
struct GModWorkshopSection: View {
    let japanese: Bool
    let choose: (URL) -> Void
    @State private var input = ""
    @State private var item: SourceWorkshopItem?
    @State private var job: Task<Void,Never>?
    @State private var message: String?
    @State private var error: String?
    @State private var generation = UUID()

    var body: some View {
        Section {
            TextField(japanese ? "公開アイテムのURLまたはID" : "Public item URL or ID", text: $input)
                .autocorrectionDisabled()
                .accessibilityIdentifier("garryspad.workshop.id")
                .disabled(job != nil)
                .onChange(of: input) { _ in
                    item = nil
                    error = nil
                    message = nil
                }
            if job != nil {
                HStack {
                    ProgressView()
                    Text(item == nil ? (japanese ? "照会中" : "Looking up") :
                            (japanese ? "取得・検証中" : "Downloading and checking"))
                    Spacer()
                    Button(japanese ? "中止" : "Cancel") { cancel() }
                }
            } else if item == nil {
                Button(japanese ? "Workshop を照会" : "Look up Workshop item") { start(nil) }
                    .disabled(input.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            }
            if let item {
                VStack(alignment:.leading,spacing:4) {
                    Text(item.title).font(.headline)
                    if let bytes = item.size {
                        Text(ByteCountFormatter.string(fromByteCount:Int64(bytes),countStyle:.file))
                            .font(.caption).foregroundColor(.secondary)
                    }
                }
                Link(japanese ? "Steam で詳細を確認" : "Details on Steam", destination:item.page)
                if !item.direct {
                    Text(japanese
                         ? "Steam が配布URLを公開していません。PCのSteamまたはSteamCMDで入手した .gma を下で選択してください。"
                         : "Steam supplies no file URL. Select a .gma obtained using Steam or SteamCMD below.")
                        .foregroundColor(.secondary)
                } else if job == nil && message == nil {
                    Button(japanese ? "取得して選択" : "Download and select") { start(item) }
                        .accessibilityIdentifier("garryspad.workshop.download")
                }
            }
            if let error { Text(error).foregroundColor(.red) }
            if let message { Text(message).foregroundColor(.secondary) }
        } header: {
            Text("Steam Workshop")
        } footer: {
            Text(japanese
                 ? "公開された GMod 用の単体アドオンに対応。展開前後とも上限は256 MiBです。取得後、下のスイッチで有効にできます。"
                 : "Public single GMod add-ons, up to 256 MiB before and after unpacking. Enable manually below.")
        }
        .onDisappear { cancel() }
    }

    private func cancel() {
        generation = UUID()
        job?.cancel()
        job = nil
    }

    private func start(_ download: SourceWorkshopItem?) {
        guard job == nil else { return }
        let ticket = UUID()
        generation = ticket
        let query = input
        error = nil
        message = nil
        job = Task { @MainActor in
            defer { if generation == ticket { job = nil } }
            do {
                if let download {
                    let file = try await SourceWorkshop.download(download)
                    guard !Task.isCancelled, generation == ticket else { return }
                    choose(file)
                    message = japanese ? "取得済み。アドオンはまだ無効です。" : "Downloaded. Add-ons are still disabled."
                } else {
                    let result = try await SourceWorkshop.lookup(query)
                    guard !Task.isCancelled, generation == ticket else { return }
                    item = result
                }
            } catch {
                guard !Task.isCancelled, generation == ticket else { return }
                self.error = explanation(error)
            }
        }
    }

    private func explanation(_ failure: Error) -> String {
        switch failure as? SourceWorkshopError {
        case .invalidID: return japanese ? "WorkshopのURLまたは数字のIDを入力してください。" : "Enter a Workshop URL or numeric ID."
        case .wrongGame: return japanese ? "GMod用のアイテムではありません。" : "This item belongs to a different game."
        case .unavailable, .notPublic: return japanese ? "この公開アイテムを確認できません。" : "Public item unavailable."
        case .invalidArchive: return japanese ? "GMAの形式、サイズ、またはCRCの検証に失敗しました。" : "Invalid GMA format, size or CRC."
        case .tooLarge: return japanese ? "容量上限を超えています。" : "Item is too large."
        default: return japanese ? "取得できません。接続と空き容量を確認してください。" : "Check your connection and free space."
        }
    }
}

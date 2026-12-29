import GModGameSession
import Foundation
import SwiftUI
import GModEngine

@MainActor
struct GModWorkshopSection: View {
    let japanese: Bool
    let choose: (GModWorkshopSelection) -> Void
    @State private var input = ""
    @State private var catalog: SourceWorkshopCatalog?
    @State private var selected = Set<UInt64>()
    @State private var job: Task<Void,Never>?
    @State private var message: String?
    @State private var error: String?
    @State private var generation = UUID()
    @State private var progress = ""

    var body: some View {
        Section {
            TextField(japanese ? "アイテム・コレクションのURLまたはID" : "Item or collection URLs or IDs", text:$input)
                .autocorrectionDisabled()
                .accessibilityIdentifier("garryspad.workshop.id")
                .disabled(job != nil)
                .onChange(of:input) { _ in
                    catalog = nil
                    selected.removeAll()
                    message = nil
                    error = nil
                }
            if let catalog {
                if catalog.items.count > 1 {
                    selectionSummary(catalog)
                }
                ForEach(catalog.items,id:\.id) { row in
                    detail(row)
                }
                if !catalog.unavailableIDs.isEmpty {
                    Text((japanese ? "取得対象外のID　" : "Unavailable IDs  ") +
                         catalog.unavailableIDs.map { String($0) }.joined(separator:", "))
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            if job != nil {
                HStack {
                    ProgressView()
                    Text(progress)
                    Spacer()
                    Button(japanese ? "中止" : "Cancel") { cancel() }
                }
            } else if catalog == nil {
                Button(japanese ? "Workshop を照会" : "Look up Workshop items") { start(false) }
                    .disabled(input.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            } else {
                Button(japanese ? "選択した\(selected.count)件を取得" : "Download \(selected.count) selected") { start(true) }
                    .accessibilityIdentifier("garryspad.workshop.download")
                    .disabled(selected.isEmpty || compressedSize(catalog) > SourceWorkshop.limit)
            }
            if let error { Text(error).foregroundColor(.red) }
            if let message { Text(message).foregroundColor(.secondary) }
        } header: {
            Text("Steam Workshop")
        } footer: {
            Text(japanese
                 ? "空白かカンマで複数指定できます。選択の合計は展開後256 MiBまで。信頼できるものだけを選び、取得後に上のスイッチで有効にしてください。"
                 : "Separate IDs with spaces or commas. Up to 256 MiB unpacked in total. Choose trusted add-ons and enable them with the switch above.")
        }
        .onDisappear { cancel() }
    }

    private func compressedSize(_ result: SourceWorkshopCatalog?) -> Int {
        guard let result else { return 0 }
        return result.items.reduce(0) { sum, item in
            sum + (selected.contains(item.id) && item.direct ? (item.size ?? 0) : 0)
        }
    }

    private func selectionSummary(_ result: SourceWorkshopCatalog) -> some View {
        let bytes = compressedSize(result)
        let size = ByteCountFormatter.string(fromByteCount:Int64(bytes),countStyle:.binary)
        let direct = result.items.filter(\.direct).map(\.id)
        return VStack(alignment:.leading,spacing:6) {
            Text(japanese ? "Steam 配布 \(direct.count)件 / 選択中 \(selected.count)件"
                          : "\(direct.count) Steam downloads / \(selected.count) selected")
            Text(japanese ? "選択した Steam 配布分の容量　\(size)" : "Steam download size  \(size)")
                .font(.caption).foregroundColor(.secondary)
            if bytes > SourceWorkshop.limit {
                Text(japanese ? "256 MiB を超えます。選択数を減らしてください。"
                              : "Over 256 MiB. Select fewer items.").foregroundColor(.red)
            }
            HStack {
                Button(japanese ? "Steam 配布分を選択" : "Select Steam files") {
                    selected.formUnion(direct)
                }
                Spacer()
                Button(japanese ? "選択を解除" : "Clear selection") { selected.removeAll() }
            }
            .buttonStyle(.borderless)
            .disabled(job != nil)
        }
    }

    @ViewBuilder
    private func detail(_ row: SourceWorkshopItem) -> some View {
        VStack(alignment:.leading,spacing:6) {
            Text(row.title).font(.headline)
            Link(japanese ? "Steam で詳細を確認" : "Details on Steam", destination:row.page).font(.caption)
            if row.direct || row.authorRepository != nil {
                if !row.direct, let repo = row.authorRepository, let link = URL(string:"https://github.com/" + repo) {
                    Link(repo,destination:link)
                    Text(japanese ? "作者の開発版です。Workshop 版と内容が異なることがあります。"
                                  : "The author's development version can differ from the Workshop release.")
                        .font(.caption).foregroundColor(.secondary)
                }
                Toggle(isOn:Binding(get:{ selected.contains(row.id) },set:{ value in
                    if value { selected.insert(row.id) } else { selected.remove(row.id) }
                    message = nil
                })) {
                    if row.direct {
                        Text("Steam  " + (row.size.map { ByteCountFormatter.string(fromByteCount:Int64($0),countStyle:.file) } ?? ""))
                    } else { Text(japanese ? "作者の GitHub 版を取得" : "Use the author's GitHub version") }
                }.disabled(job != nil)
            } else {
                Text(japanese ? "Steam の配布URLがなく、直接取得できません。" : "Steam provides no direct download URL.")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
    }

    private func cancel() {
        generation = UUID()
        job?.cancel()
        job = nil
    }

    private func start(_ download: Bool) {
        guard job == nil else { return }
        let ticket = UUID()
        generation = ticket
        let query = input
        let selection = catalog?.items.filter { selected.contains($0.id) } ?? []
        error = nil
        message = nil
        progress = japanese ? "処理中" : "Working"
        job = Task { @MainActor in
            defer { if generation == ticket { job = nil } }
            do {
                if download {
                    let authors = Set(selection.filter { !$0.direct }.map(\.id))
                    let file = try await GModWorkshopImport.fetchSelection(selection,authorIDs:authors) { index,count in
                        await MainActor.run {
                            if generation == ticket { progress = "\(index) / \(count)" }
                        }
                    }
                    guard !Task.isCancelled, generation == ticket else { return }
                    choose(file)
                    message = japanese ? "取得済み。アドオンはまだ無効です。" : "Downloaded. Add-ons are still disabled."
                } else {
                    let result = try await SourceWorkshop.catalog(query)
                    guard !Task.isCancelled, generation == ticket else { return }
                    catalog = result
                    selected = Set(result.items.filter(\.direct).map(\.id))
                    if result.items.isEmpty { message = japanese ? "対象の公開アイテムがありません。" : "No public items available." }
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

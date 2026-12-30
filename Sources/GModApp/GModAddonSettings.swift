import Foundation
import GModGameAssets
import GModGameSession
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct GModAddonSettings: View {
    @ObservedObject var selection: GModAddonSelection
    let japanese: Bool
    let paused: Bool
    let canStartMap: Bool
    let startMap: (GModAddonMapName) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var choosing = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle(isOn: Binding(get: { selection.enabled }, set: { selection.setEnabled($0) })) {
                        Label(
                            japanese ? "アドオンを有効にする" : "Enable add-ons",
                            systemImage: selection.enabled ? "puzzlepiece.extension.fill" : "puzzlepiece.extension"
                        )
                    }
                    .disabled(!selection.canEnable)
                    .accessibilityIdentifier("garryspad.addons.enabled")
                    if paused {
                        Text(japanese ? "一時停止中のマップは現在の設定で再開します。変更は次のマップに反映されます。"
                             : "These changes apply when you start a new map. Resuming keeps the current session unchanged.")
                    }
                } header: {
                    Text(japanese ? "次のマップで使用" : "Next map")
                } footer: {
                    Text(japanese
                        ? "有効にすると、選択したアドオンとコンテンツZIP内の addons にある Lua を実行します。信頼できるものだけを有効にしてください。"
                        : "Enabling runs Lua from your selection and the content ZIP’s addons folder. Enable only trusted add-ons.")
                }
                Section {
                    if selection.check != nil {
                        HStack {
                            ProgressView()
                            Text(japanese ? "アドオンを確認中" : "Checking add-ons")
                            Spacer()
                            Button(japanese ? "中止" : "Cancel") { selection.cancel() }
                        }
                    } else {
                        Button { choosing = true } label: {
                            Label(japanese ? "アドオンを選択" : "Choose add-ons", systemImage: "folder.badge.plus")
                        }
                        .accessibilityIdentifier("garryspad.addons.choose")
                    }
                    if let notice = selection.notice {
                        Label(notice.message(japanese: japanese), systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                            .accessibilityIdentifier("garryspad.addons.notice")
                    }
                    if let preview = selection.preview {
                        previewRows(preview)
                    } else if selection.hasBookmark && selection.check == nil {
                        Button(japanese ? "保存した場所を再確認" : "Retry saved location") {
                            selection.restoreIfNeeded()
                        }
                    }
                    if selection.preview != nil || selection.hasBookmark {
                        Button(japanese ? "選択を解除" : "Clear selection", role: .destructive) {
                            selection.clear()
                        }
                        .accessibilityIdentifier("garryspad.addons.clear")
                    }
                } header: {
                    Text(japanese ? "ファイル" : "Files")
                } footer: {
                    Text(japanese
                        ? "フォルダ、.zip、.gma、*_legacy.bin に対応しています。ZIP は1つにつき1アドオンです。複数使う場合はまとめて入れたフォルダを選んでください。Steam の 4000 フォルダや ID フォルダも選べます。同じ ID に複数ある場合はファイルを直接選んでください。選び直すとスイッチはオフになります。"
                        : "Choose a folder, .zip, .gma or *_legacy.bin. Use one add-on per ZIP or a folder for multiple add-ons. Steam’s 4000 and item ID folders are supported. For multiple builds of one ID, choose a file directly. A new selection turns the switch off.")
                }
                if let preview = selection.preview,
                   !preview.maps.isEmpty || !preview.oversizedMaps.isEmpty {
                    Section {
                        ForEach(preview.maps, id: \.self) { map in
                            Button { startMap(map) } label: {
                                Label(map.value, systemImage: "play.circle")
                            }
                            .disabled(!selection.enabled || selection.check != nil || !canStartMap || paused)
                            .accessibilityIdentifier("garryspad.addons.map." + map.value)
                        }
                        ForEach(preview.oversizedMaps, id: \.self) { map in
                            Text(map.value + (japanese ? "（容量上限超過）" : " (over size limit)"))
                                .foregroundStyle(.secondary)
                        }
                    } header: {
                        Text(japanese ? "アドオンのマップ" : "Add-on maps")
                    } footer: {
                        if paused {
                            Text(japanese ? "マップを切り替えるには今のゲームを終了してください。"
                                : "Disconnect from the current game to switch maps.")
                        } else if !selection.enabled {
                            Text(japanese ? "アドオンを有効にするとマップを開始できます。"
                                : "Enable add-ons to start a map.")
                        } else if !canStartMap {
                            Text(japanese ? "先にコンテンツパックを読み込んでください。"
                                : "Load the content pack first.")
                        }
                    }
                }
                GModWorkshopSection(japanese: japanese) { download in
                    selection.select(download.url, download: download)
                }
                .disabled(selection.check != nil)
            }
            .navigationTitle(japanese ? "アドオン" : "Add-ons")
            .toolbar {
                Button(japanese ? "完了" : "Done") { dismiss() }
                    .disabled(selection.check != nil)
            }
            .fileImporter(
                isPresented: $choosing,
                allowedContentTypes: [
                    .folder, .zip, UTType(filenameExtension: "gma") ?? .data,
                    UTType(filenameExtension: "bin") ?? .data
                ]
            ) { result in
                selection.receive(result)
            }
        }
        .onAppear { selection.restoreIfNeeded() }
    }

    @ViewBuilder
    private func previewRows(_ preview: GModAddonPreview) -> some View {
        Label(preview.url.lastPathComponent, systemImage: preview.url.hasDirectoryPath ? "folder.fill" : "doc.fill")
            .lineLimit(2)
            .truncationMode(.middle)
            .accessibilityIdentifier("garryspad.addons.selected")
        DisclosureGroup(japanese
                        ? "認識したアドオン \(preview.titles.count)件 ・ モデル \(preview.models)件"
                        : "\(preview.titles.count) add-ons · \(preview.models) models") {
            ForEach(preview.titles.indices, id: \.self) { index in
                Text(verbatim: preview.titles[index]).lineLimit(2)
            }
        }
        if !preview.skipped.isEmpty {
            DisclosureGroup(japanese ? "読み込めない項目 \(preview.skipped.count)件"
                            : "\(preview.skipped.count) skipped") {
                ForEach(preview.skipped.indices, id: \.self) { index in
                    Text(verbatim: preview.skipped[index]).lineLimit(2)
                }
            }
            .foregroundStyle(.orange)
        }
        if selection.hasBookmark {
            Text(japanese ? "場所を保存しました。アプリを開き直した後は、ここで再度有効にしてください。"
                 : "Location saved. Return here to enable add-ons after restarting the app.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

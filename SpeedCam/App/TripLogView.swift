import SwiftUI

/// 設定主畫面的「行車紀錄」：開關直接放這裡，下一頁只有檔案清單（2026-12-28 使用者：不要進子選單才能開關）。
struct TripLogSettingsSection<Destination: View>: View {
    @Binding var enabled: Bool
    @ViewBuilder let destination: () -> Destination

    var body: some View {
        Section {
            Toggle("巡航時自動記錄", isOn: $enabled)
            NavigationLink("查看和分享紀錄", destination: destination)
        } header: {
            Text("行車紀錄（回報提醒問題用）")
        } footer: {
            Text("位置、提醒時間和手機狀態只存在這支手機，按「分享」才會離開手機。")
        }
    }
}

struct TripLogView: View {
    let recorder: TripRecorder
    @State private var entries: [TripRecorder.Entry]?
    @State private var revision = 0
    @State private var requestedShare: URL?
    @State private var share: ShareFiles?
    @State private var errorMessage: String?

    var body: some View {
        TripLogForm(entries: entries, onShare: { entry in
            if requestedShare == nil { requestedShare = entry.url }
        }, onDelete: { url in
            Task {
                do { try await recorder.delete(url) }
                catch { errorMessage = error.localizedDescription }
            }
        })
        .onReceive(recorder.changes) { _ in revision += 1 }
        .task(id: revision) {
            do {
                let result = try await recorder.list()
                if !Task.isCancelled { entries = result }
            } catch {
                if !Task.isCancelled { errorMessage = error.localizedDescription }
            }
        }
        .task(id: requestedShare) {
            guard let url = requestedShare else { return }
            defer { requestedShare = nil }
            do {
                let copy = try await recorder.share(url)
                guard !Task.isCancelled else { recorder.discardShare(); return }
                share = ShareFiles(urls: [copy])
            } catch {
                recorder.discardShare()
                if !Task.isCancelled { errorMessage = error.localizedDescription }
            }
        }
        .sheet(item: $share, onDismiss: recorder.discardShare) { item in
            ShareSheet(urls: item.urls) { errorMessage = $0 }
        }
        .alert("行車紀錄操作失敗", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(errorMessage ?? "") }
    }
}

private struct TripLogForm: View {
    let entries: [TripRecorder.Entry]?
    let onShare: (TripRecorder.Entry) -> Void
    let onDelete: (URL?) -> Void
    @State private var confirmDelete = false

    private static let date: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MM/dd HH:mm"
        return formatter
    }()

    var body: some View {
        Form {
            Section {
                if let entries {
                    if entries.isEmpty {
                        Text("還沒有紀錄。在設定打開「巡航時自動記錄」就會開始。")
                    }
                    ForEach(entries) { entry in
                        let minutes = Int(entry.duration / 60)
                        let duration = minutes == 0 ? "未滿 1 分鐘" : "\(minutes) 分鐘"
                        let size = ByteCountFormatter.string(fromByteCount: Int64(entry.bytes), countStyle: .decimal)
                        Button { onShare(entry) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("\(Self.date.string(from: entry.start))・\(duration)・\(size)")
                                        .fixedSize(horizontal: false, vertical: true)
                                    if entry.isRecording { Text("記錄中").font(.footnote.weight(.semibold)) }
                                }
                                Spacer(minLength: 4)
                                Image(systemName: "square.and.arrow.up").accessibilityHidden(true)
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .accessibilityHint("分享這趟行車紀錄")
                        .swipeActions {
                            if !entry.isRecording {
                                Button("刪除紀錄", role: .destructive) { onDelete(entry.url) }
                            }
                        }
                    }
                } else {
                    ProgressView("讀取行車紀錄")
                }
            } footer: {
                Text("點一筆可以分享，往左滑可以刪除。內容有每秒位置、氣壓高度和提醒時間，選機車時再加上車身的轉動和晃動（用來核對傾角），以及 App 每 10 秒的 CPU、記憶體、電量和發熱狀態。氣壓高度要允許「動作與健身」，不允許仍會記位置。最多保留 10 趟，超過會自動刪掉最舊的。")
            }
            if let entries, !entries.isEmpty {
                Section {
                    Button(role: .destructive) { confirmDelete = true } label: {
                        Text("全部刪除").frame(minHeight: 44)
                    }
                    .disabled(!entries.contains { !$0.isRecording })
                }
            }
        }
        .navigationTitle("行車紀錄")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("刪除全部已結束的行車紀錄？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("全部刪除", role: .destructive) { onDelete(nil) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("刪除後無法復原。正在記錄的這趟會保留。")
        }
    }
}

struct TripLogGalleryView: View {
    @State private var enabled: Bool
    @State private var entries: [TripRecorder.Entry]
    @State private var showSampleNotice = false
    private let scenario: String

    init() {
        let arguments = ProcessInfo.processInfo.arguments
        let mode = arguments.firstIndex(of: "-galleryTripLog").flatMap { arguments.dropFirst($0 + 1).first } ?? ""
        scenario = mode
        _enabled = State(initialValue: mode != "empty")
        let start = DateComponents(calendar: Calendar(identifier: .gregorian), timeZone: .current,
                                   year: 2026, month: 11, day: 30, hour: 14, minute: 5).date!
        let samples = [TripRecorder.Entry(url: URL(fileURLWithPath: "/sample-a.csv"), start: start,
                           duration: 52 * 60, bytes: 1_200_000, isRecording: mode == "recording"),
                       TripRecorder.Entry(url: URL(fileURLWithPath: "/sample-b.csv"), start: start.addingTimeInterval(-86400),
                           duration: 17 * 60, bytes: 390_000, isRecording: false)]
        _entries = State(initialValue: mode == "empty" ? [] : samples)
    }

    var body: some View {
        AdaptiveNavigationStack {
            switch scenario {
            case "list", "empty", "recording": form
            case "settings":
                Form { TripLogSettingsSection(enabled: $enabled) { form } }
                    .navigationTitle("設定")
                    .navigationBarTitleDisplayMode(.inline)
            default: Text("無效的行車紀錄 gallery 情境：\(scenario)")
            }
        }
        .alert("這是畫面示例，沒有可分享的檔案。", isPresented: $showSampleNotice) {
            Button("好", role: .cancel) {}
        }
        .frame(maxWidth: 375)
        .frame(maxWidth: .infinity)
    }

    private var form: some View {
        TripLogForm(entries: entries, onShare: { _ in showSampleNotice = true },
                    onDelete: { url in entries.removeAll { !$0.isRecording && (url == nil || $0.url == url) } })
    }
}

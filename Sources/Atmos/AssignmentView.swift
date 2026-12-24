import AppKit
import AtmosCore
import SwiftUI
import UniformTypeIdentifiers

struct AssignmentView: View {
    static let windowID = "assignments"

    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(
                """
                枠の「写真を選ぶ」から写真を割り当てます。
                ・画像ファイルを選ぶ…: 手元の画像を macOS の「背景」に登録して割り当てます。初回だけ、写真の保管フォルダの許可が必要です。
                ・Photo Booth の今の写真: Photo Booth を開き、画面右上のカメラのアイコンから「背景」をオンにして、写真を選んでおきます。
                """
            )
            .fixedSize(horizontal: false, vertical: true)
            Button("Photo Booth を開く") {
                NSWorkspace.shared.open(URL(filePath: "/System/Applications/Photo Booth.app"))
            }
            Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                GridRow {
                    Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    ForEach(TimeOfDay.allCases, id: \.self) { time in
                        Text(time == .evening ? "夕方（任意）" : time.name).font(.headline)
                    }
                }
                ForEach(WeatherKind.allCases, id: \.self) { weather in
                    GridRow(alignment: .top) {
                        Text(weather.slotName).font(.headline)
                        ForEach(TimeOfDay.allCases, id: \.self) { time in
                            SlotCell(model: model, slot: Slot(time, weather))
                        }
                    }
                    if let notice = model.captureNotice, notice.slot.weather == weather {
                        WarningLabel(text: notice.message)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .gridCellUnsizedAxes(.horizontal)
                    }
                }
            }
        }
        .padding()
        .frame(width: 580)
    }
}

private struct SlotCell: View {
    let model: AppModel
    let slot: Slot

    var body: some View {
        let candidate = model.candidate.flatMap { $0.slot == slot ? $0 : nil }
        let assigned = model.isAssigned(slot)
        VStack(spacing: 4) {
            Thumbnail(image: candidate?.thumbnail ?? model.thumbnails[slot], width: 144, height: 96)
                .overlay(alignment: .topTrailing) {
                    if slot.timeOfDay == .evening && assigned && model.candidate == nil {
                        Button {
                            model.clearEveningPhoto(for: slot)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .background(.regularMaterial, in: Circle())
                        }
                        .buttonStyle(.borderless)
                        .help("昼の写真に戻す")
                        .accessibilityLabel("昼の写真に戻す")
                        .disabled(model.isCapturing)
                        .padding(4)
                    }
                }
            Group {
                if candidate != nil {
                    Text("この写真を割り当てますか？")
                } else if model.registeringSlot == slot {
                    Text("登録中…")
                } else if model.unusableSlots.contains(slot) {
                    WarningLabel(text: "写真を取得できません")
                } else if !assigned {
                    Text(slot.timeOfDay == .evening ? "昼の写真を使います" : "未割り当て")
                        .foregroundStyle(.secondary)
                } else {
                    Color.clear
                }
            }
            .font(.caption)
            .lineLimit(1)
            .frame(height: 18)
            Group {
                if candidate != nil {
                    HStack {
                        Button("取り消す") { model.cancelCandidate() }
                        Button("確定") { model.confirmCandidate() }
                            .buttonStyle(.borderedProminent)
                    }
                } else {
                    Menu("写真を選ぶ") {
                        Button("画像ファイルを選ぶ…") {
                            guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
                            Task {
                                await model.registerPhoto(
                                    for: slot,
                                    chooseImage: { await choosePhoto(in: window, for: slot) },
                                    chooseFolder: { await choosePhoto(in: window, for: slot, folder: $0) })
                            }
                        }
                        Button("Photo Booth の今の写真") { Task { await model.capture(for: slot) } }
                    }
                    .disabled(model.isCapturing)
                }
            }
            .frame(height: 26)
        }
        .frame(width: 152)
    }
}

@MainActor
private func choosePhoto(in window: NSWindow, for slot: Slot, folder: URL? = nil) async -> URL? {
    guard window.isVisible else { return nil }
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = false
    panel.canChooseFiles = folder == nil
    panel.canChooseDirectories = folder != nil
    panel.canCreateDirectories = false
    if let folder {
        panel.identifier = NSUserInterfaceItemIdentifier("background-folder")
        panel.directoryURL = folder
        panel.prompt = "許可"
        panel.message = "写真の保管フォルダを使えるようにします。このまま「許可」を押してください。"
    } else {
        panel.identifier = NSUserInterfaceItemIdentifier("background-image")
        panel.allowedContentTypes = [.image]
        panel.prompt = "登録して割り当てる"
        panel.message = "「\(slot.name)」に割り当てる画像を選んでください。登録した写真は、枠から外しても macOS の「背景」に残ります。"
    }
    let response = await panel.beginSheetModal(for: window)
    panel.orderOut(nil)
    return response == .OK ? panel.url : nil
}

struct Thumbnail: View {
    let image: CGImage?
    var width: CGFloat = 80
    var height: CGFloat = 54

    var body: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
            }
        }
        .frame(width: width, height: height)
    }
}

struct WarningLabel: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.caption)
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
    }
}

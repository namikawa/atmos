import AppKit
import AtmosCore
import SwiftUI

struct AssignmentView: View {
    static let windowID = "assignments"

    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(
                """
                1. Photo Booth を開き、画面右上に出るカメラのアイコンを押す
                2. 「背景」をオンにし、横の小さな画像を押して写真を選ぶ（手元の画像ファイルもここで追加できます）
                3. 割り当てる枠の「今の写真を記憶」を押し、写真を確かめて「確定」を押す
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
                    Button("今の写真を記憶") { Task { await model.capture(for: slot) } }
                        .disabled(model.isCapturing)
                }
            }
            .frame(height: 26)
        }
        .frame(width: 152)
    }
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

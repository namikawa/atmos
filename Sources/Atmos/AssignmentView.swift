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
            ForEach(Slot.allCases, id: \.self) { slot in
                Divider()
                SlotRow(model: model, slot: slot) {
                    Button("今の写真を記憶") { Task { await model.capture(for: slot) } }
                        .disabled(model.isCapturing)
                }
                if let notice = model.captureNotice, notice.slot == slot {
                    WarningLabel(text: notice.message)
                }
                if let candidate = model.candidate, candidate.slot == slot {
                    HStack {
                        Thumbnail(image: candidate.thumbnail)
                        Text("この写真を割り当てますか？")
                        Spacer()
                        Button("取り消す") { model.cancelCandidate() }
                        Button("確定") { model.confirmCandidate() }
                            .buttonStyle(.borderedProminent)
                    }
                    .padding(.leading, 24)
                }
            }
        }
        .padding()
        .frame(width: 480)
    }
}

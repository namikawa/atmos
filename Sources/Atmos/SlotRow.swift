import AtmosCore
import SwiftUI

struct SlotRow<Actions: View>: View {
    let model: AppModel
    let slot: Slot
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack {
            Thumbnail(image: model.thumbnails[slot])
            VStack(alignment: .leading) {
                Text(slot.name)
                if !model.isAssigned(slot) {
                    Text("未割り当て").font(.caption).foregroundStyle(.secondary)
                } else if model.unusableSlots.contains(slot) {
                    WarningLabel(text: "写真を取得できません")
                }
            }
            Spacer()
            actions
        }
    }
}

struct Thumbnail: View {
    let image: CGImage?

    var body: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
            }
        }
        .frame(width: 80, height: 54)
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

import AtmosCore
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    static let windowID = "settings"
    let model: AppModel
    let loginItem: LoginItem

    var body: some View {
        let time = model.scheduleTime
        let times = model.switchTimes(at: time)
        let custom = Binding(
            get: { model.customSwitchTimes != nil },
            set: { if $0 { model.startCustomSwitchTimes() } else { model.useAutomaticSwitchTimes() } })
        VStack(alignment: .leading, spacing: 12) {
            SwitchStatus(model: model, inSettings: true)
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                Text("天気と日の入りの場所").font(.headline)
                Picker("都道府県", selection: Binding(get: { model.prefecture }, set: { model.setPrefecture($0) })) {
                    ForEach(Prefecture.all, id: \.code) { prefecture in
                        Text("\(prefecture.name)（\(prefecture.city)）").tag(prefecture)
                    }
                }
                .pickerStyle(.menu)
                Text(model.customSwitchTimes == nil
                    ? "都道府県庁所在地の天気と月ごとの日の入りを使います。"
                    : "選んだ場所は天気だけに使います。指定した時刻は変わりません。")
                    .foregroundStyle(.secondary)
            }
            Divider()
            Text("切り替える時刻（日本時間）").font(.headline)
            Picker("切り替える時刻", selection: custom) {
                Text("自動（選んだ場所の日の入りに合わせる）").tag(false)
                Text("時刻を指定する").tag(true)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            HStack(spacing: 16) {
                ForEach(TimeOfDay.allCases, id: \.self) { period in
                    let range = times.range(for: period)
                    DatePicker(
                        period.name,
                        selection: Binding(
                            get: { SwitchTime.date(for: model.switchTimes(at: time)[period], on: time) },
                            set: { model.setSwitchTime(period, minute: SwitchTime.minute(at: $0)) }),
                        in: SwitchTime.date(for: range.lowerBound, on: time)...SwitchTime.date(for: range.upperBound, on: time),
                        displayedComponents: .hourAndMinute
                    )
                    .datePickerStyle(.stepperField)
                }
            }
            .environment(\.calendar, SwitchTime.tokyo)
            .environment(\.timeZone, SwitchTime.tokyo.timeZone)
            .environment(\.locale, tokyoLocale)
            .disabled(model.customSwitchTimes == nil)
            Text("昼、夕方、夜の順に、1 分以上あけて指定します。")
                .foregroundStyle(.secondary)
            Divider()
            Toggle(isOn: Binding(
                get: { model.deferWhileCameraInUse }, set: { model.setDeferWhileCameraInUse($0) })
            ) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("カメラの使用中は切り替えない")
                    Text("オンの間、カメラの使用中でも反映するのは「今すぐ反映」か「自動切替を開始」を押したときだけです。")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Toggle(isOn: Binding(get: { model.slowTransition }, set: { model.setSlowTransition($0) })) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("ゆっくり切り替える")
                    Text("カメラの使用中に写真が替わるとき、8 秒かけて替えます。\n「写真の割り当て」で画像ファイルを登録し、フォルダを許可するまでは、通常の速さで替わります。")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Toggle(
                "ログイン時に起動する",
                isOn: Binding(get: { loginItem.isEnabled }, set: { loginItem.setEnabled($0) }))
            if loginItem.changeFailed {
                VStack(alignment: .leading) {
                    WarningLabel(text: "ログイン時の起動を変更できませんでした")
                    Button("システム設定を開く") { SMAppService.openSystemSettingsLoginItems() }
                }
                .padding(.leading, 22)
            }
            Divider()
            Text("天気は [Open-Meteo](https://open-meteo.com/)（[CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)）と[気象庁](https://www.jma.go.jp/)のデータを 3 区分に加工しています。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding()
        .frame(width: 460)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            loginItem.refresh()
        }
    }
}

struct SwitchStatus: View {
    let model: AppModel
    var inSettings = false

    var body: some View {
        let time = model.scheduleTime
        let status = model.mode == .auto ? "自動切替中" : "一時停止中"
        VStack(alignment: .leading, spacing: 4) {
            Text("\(status)（\(model.prefecture.name)）")
            if model.mode == .auto {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 4) {
                    if let next = model.nextSwitch(after: time) {
                        let when = next.at.tokyoTime
                        GridRow {
                            Text("次の切替").fixedSize()
                            Text(inSettings
                                ? "\(when) に「\(next.slot.name)」へ（今の天気が続く場合）"
                                : "\(when) \(next.slot.name)（今の天気が続く場合）")
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    if let when = model.nextWeatherCheck(after: time)?.tokyoTime {
                        GridRow {
                            Text("天気の確認").fixedSize()
                            Text(inSettings ? "\(when)（天気によって写真が替わることがあります）" : when)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                if model.isWaitingForCamera {
                    Text("カメラの停止を確認するまで反映を待っています")
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if inSettings {
                Text("自動切替を開始すると予定が表示されます").foregroundStyle(.secondary)
            }
        }
    }
}

private let tokyoLocale = Locale(identifier: "ja-JP-u-hc-h23")

extension Date {
    var tokyoTime: String {
        formatted(.verbatim(
            "\(hour: .defaultDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
            locale: tokyoLocale, timeZone: SwitchTime.tokyo.timeZone, calendar: SwitchTime.tokyo))
    }

    var tokyoDateAndTime: String {
        let day = formatted(Date.FormatStyle(
            date: .abbreviated, time: .omitted, locale: tokyoLocale,
            calendar: SwitchTime.tokyo, timeZone: SwitchTime.tokyo.timeZone))
        return "\(day) \(tokyoTime)"
    }
}

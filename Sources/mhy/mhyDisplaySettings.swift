import SwiftUI
import mhyPlayCore

struct mhyResolutionOptions: View {
    @Binding var display: mhyDisplaySettings
    @State private var screen = mhyDisplaySettings.screenSize

    var body: some View {
        let size = display.dimensions(screen: screen)
        VStack(alignment: .leading, spacing: 12) {
            if (1...4).contains(display.mode) {
                HStack(spacing: 16) {
                    if display.mode == 1 {
                        Text("显示器分辨率")
                    } else {
                        Picker("长宽比", selection: $display.aspect) { ratioOptions(offset: 0) }
                            .pickerStyle(.radioGroup).horizontalRadioGroupLayout()
                    }
                    Spacer(minLength: 0)
                    Text("\(size.width.formatted(.number.grouping(.never))) × \(size.height.formatted(.number.grouping(.never)))")
                        .monospacedDigit()
                }
            } else if display.mode == 5 {
                HStack(spacing: 16) {
                    dimension("宽度", $display.width, range: 320...8192)
                    Spacer()
                    dimension("高度", $display.height, range: 240...8192)
                }
            } else if display.mode == 6 {
                Picker("长宽比", selection: $display.resizeMode) {
                    Text("自由").tag(0)
                    Text("自定义").tag(1)
                    ratioOptions(offset: 2)
                }.pickerStyle(.radioGroup).horizontalRadioGroupLayout()
                if display.resizeMode == 1 {
                    HStack(spacing: 12) {
                        Text("自定义比例")
                        TextField("宽度", value: $display.ratioWidth, format: .number.grouping(.never)).modifier(mhySettingsInput())
                        Text(":").accessibilityHidden(true)
                        TextField("高度", value: $display.ratioHeight, format: .number.grouping(.never)).modifier(mhySettingsInput())
                    }
                }
            }
            HStack(spacing: 12) {
                Text("分辨率缩放")
                if (1...5).contains(display.mode) {
                    Text("固定窗口，不能拖动边缘调整大小").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Stepper {
                    TextField("缩放倍数", value: $display.scale, format: .number.grouping(.never).precision(.fractionLength(1)))
                        .modifier(mhySettingsInput()).frame(width: 100)
                } onIncrement: {
                    display.scale = (display.scale * 10 + 1).rounded() / 10
                } onDecrement: {
                    display.scale = max(0.5, (display.scale * 10 - 1).rounded() / 10)
                }
                Button("恢复默认") { display.scale = 2 }.buttonStyle(.link)
            }
            if Double(size.width) * Double(size.height) * display.scale >= 5_242_880 {
                Label("分辨率或缩放较高，可能增加显存占用或导致游戏退出。", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(mhyTheme.gold).font(.caption)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            screen = mhyDisplaySettings.screenSize
        }
    }

    private func ratioOptions(offset: Int) -> some View {
        ForEach(mhyDisplaySettings.ratios.indices, id: \.self) { i in
            let ratio = mhyDisplaySettings.ratios[i]
            Text(verbatim: "\(ratio.0):\(ratio.1)").tag(i + offset)
        }
    }

    private func dimension(_ title: String, _ value: Binding<Int>, range: ClosedRange<Int>) -> some View {
        HStack {
            Text(title)
            Stepper(value: value, in: range) {
                TextField(title, value: value, format: .number.grouping(.never))
                    .modifier(mhySettingsInput()).frame(width: 125)
            }
        }
    }
}

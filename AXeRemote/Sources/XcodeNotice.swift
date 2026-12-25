import RemoteCore
import SwiftUI

/// No valid Xcode is selected on this Mac, so nothing can start. Neither `axe` nor the app picks
/// one: this says so, gives the `xcode-select` command, and opens Terminal to run it in.
struct XcodeNotice: View {
    @Environment(AppModel.self) private var model
    /// In the menu, where there is no room beside the words: the button goes under them.
    var compact = false
    var dismiss: () -> Void = {}

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: compact ? 13 : 15))
                .foregroundStyle(Color("ToneWarn"))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(Presenter.xcodeTitle)
                    .font(.system(size: compact ? 12 : 13, weight: .semibold))
                Text(Presenter.xcodeDetail)
                    .font(.system(size: compact ? 11.5 : 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(Presenter.xcodeCommand)
                    .font(.system(size: compact ? 11 : 11.5, design: .monospaced))
                    .textSelection(.enabled)
                    // One line: a command broken in the middle of its path is not one to copy.
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .padding(.top, 1)
                if compact {
                    button
                        .controlSize(.small)
                        .padding(.top, 5)
                }
            }
            if !compact {
                Spacer(minLength: 8)
                button
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color("ToneWarn").opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color("ToneWarn").opacity(0.35), lineWidth: 0.5))
    }

    private var button: some View {
        Button("Open Terminal") {
            dismiss()
            model.openTerminal()
        }
    }
}

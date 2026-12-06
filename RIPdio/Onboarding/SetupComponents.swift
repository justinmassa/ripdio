import AppKit
import SwiftUI
import RIPdioKit

/// Rdio's blue button (white label), used for the one main action on a step.
struct BlueButton: View {
    let title: String
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.white)
                .padding(.horizontal, 14)
                .frame(height: 28)
                .background(RoundedRectangle(cornerRadius: 3).fill(ShellColor.blueButtonTop))
                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(ShellColor.blueButtonBorder, lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)
    }
}

/// A blue text link that opens a web page in the default browser.
struct WebLink: View {
    let title: String
    let url: URL

    var body: some View {
        Button { SetupLinks.open(url) } label: {
            HStack(spacing: 3) {
                Text(title)
                Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold))
            }
            .font(.system(size: 13))
            .foregroundStyle(Color.rdio(.accent))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(url.absoluteString)
        .accessibilityHint("Opens \(url.host() ?? "the page") in your browser")
    }
}

/// One numbered instruction: grey number, body text, optional controls beneath.
struct NumberedStep<Content: View>: View {
    let number: Int
    let text: String
    @ViewBuilder var content: Content

    init(_ number: Int, _ text: String, @ViewBuilder content: () -> Content = { EmptyView() }) {
        self.number = number
        self.text = text
        self.content = content()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number).")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.rdio(.textSecondary))
                .frame(width: 18, alignment: .trailing)
            VStack(alignment: .leading, spacing: 8) {
                Text(text)
                    .font(.system(size: 13))
                    .foregroundStyle(Color.rdio(.textPrimary))
                    .fixedSize(horizontal: false, vertical: true)
                content
            }
        }
    }
}

/// A value to paste somewhere else, shown read-only with a Copy button.
struct CopyValueRow: View {
    let value: String
    @State private var copied = false

    var body: some View {
        HStack(spacing: 8) {
            Text(value)
                .font(.system(size: 13, design: .monospaced))
                .foregroundStyle(Color.rdio(.textPrimary))
                .textSelection(.enabled)
                .padding(.horizontal, 8)
                .frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 3).fill(ShellColor.field))
                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(ShellColor.controlBorder, lineWidth: 1))
            RdioButton(title: copied ? "Copied" : "Copy", symbol: copied ? "checkmark" : "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(value, forType: .string)
                copied = true
            }
            .accessibilityLabel("Copy \(value)")
        }
    }
}

/// A labelled plain text field in Rdio's style.
struct SetupTextField: View {
    let placeholder: String
    @Binding var text: String
    var width: CGFloat = 320
    var secure = false
    var onSubmit: () -> Void = {}

    var body: some View {
        Group {
            if secure {
                SecureField(placeholder, text: $text)
            } else {
                TextField(placeholder, text: $text)
            }
        }
        .textFieldStyle(.plain)
        .font(.system(size: 13))
        .foregroundStyle(Color.rdio(.textPrimary))
        .autocorrectionDisabled()
        .onSubmit(onSubmit)
        .padding(.horizontal, 8)
        .frame(width: width, height: 26)
        .background(RoundedRectangle(cornerRadius: 3).fill(ShellColor.field))
        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(ShellColor.controlBorder, lineWidth: 1))
    }
}

/// A secret input: never shows a stored value. Shows "Saved" when one is stored, with Remove.
struct SecretInput: View {
    let placeholder: String
    @Binding var text: String
    let isSaved: Bool
    var remove: (() -> Void)?
    var onSubmit: () -> Void = {}

    var body: some View {
        HStack(spacing: 8) {
            SetupTextField(placeholder: isSaved ? "Saved. Paste a new one to replace it." : placeholder,
                           text: $text, secure: true, onSubmit: onSubmit)
            if isSaved, let remove {
                Button("Remove", action: remove)
                    .buttonStyle(.link)
                    .font(.system(size: 12))
            }
        }
    }
}

/// The result of a Check: a green tick, or the message and the exact fix in Rdio red.
struct CheckResultLine: View {
    let result: CheckResult?
    var okText = "All set"

    var body: some View {
        switch result {
        case nil: EmptyView()
        case .ok:
            Label(okText, systemImage: "checkmark.circle.fill")
                .font(.system(size: 13))
                .foregroundStyle(Color(RdioTheme.Color.success))
        case .problem(let message, let fix):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(Color(RdioTheme.Color.explicit))
                VStack(alignment: .leading, spacing: 2) {
                    Text(message).font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.rdio(.textPrimary))
                    Text(fix).font(.system(size: 13))
                        .foregroundStyle(Color.rdio(.textPrimary))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }
}

/// A Check button that runs `check` and shows its result next to it.
struct CheckButton: View {
    var title = "Check"
    @Binding var result: CheckResult?
    var okText = "All set"
    var autoRun = false
    let check: () async -> CheckResult
    @State private var running = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            RdioButton(title: running ? "Checking" : title, symbol: "checkmark.shield", enabled: !running) {
                run()
            }
            if running {
                ProgressView().controlSize(.small)
            } else {
                CheckResultLine(result: result, okText: okText)
            }
        }
        .task {
            if autoRun { run() }
        }
    }

    private func run() {
        running = true
        Task {
            let r = await check()
            result = r
            running = false
        }
    }
}

/// A Settings-style section title.
struct SetupSectionTitle: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 18, weight: .light))
            .foregroundStyle(Color.rdio(.textPrimary))
    }
}

/// Secondary explanatory text.
struct SetupNote: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(Color.rdio(.textSecondary))
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A page's vertical scroll view. In DEBUG, `-RIPdioPreviewScrollBottom` shows its end, for
/// screenshots of long pages.
struct PageScroll<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    content()
                    Color.clear.frame(height: 1).id("pageBottom")
                }
            }
            .task {
                #if DEBUG
                guard PreviewDiscovery.scrollToBottom else { return }
                try? await Task.sleep(for: .seconds(1))
                proxy.scrollTo("pageBottom", anchor: .bottom)
                #endif
            }
        }
    }
}

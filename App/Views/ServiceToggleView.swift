import SwiftUI
import AppKit

struct ServiceToggleView: View {
    let config: ServiceConfig
    @State private var isServiceActivated = false
    /// Why the last turn-on request failed. Its presence puts a warning icon on the row.
    @State private var activationError: String?
    @State private var isWarningExpanded = false

    // MARK: Environment
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    // MARK: Private State
    private let buttonSize: CGFloat = 26
    private let imagePadding: CGFloat = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Button(action: {
                    activationError = nil
                    isWarningExpanded = false
                    config.binding.wrappedValue.toggle()
                    if MobileService.serves(config.service) {
                        // The Mac listens for paired devices only while a mobile service is on.
                        Task { await MobileService.shared.servicesChanged() }
                    }
                    if config.binding.wrappedValue && !isServiceActivated {
                        Task {
                            do {
                                if config.service is HomeService {
                                    // False means the person canceled choosing iMCP Helper or pairing,
                                    // so there is nothing to warn about.
                                    if try await !HomeService.shared.activateAskingUser() {
                                        config.binding.wrappedValue = false
                                    }
                                    return
                                }
                                try await config.service.activate()
                            } catch {
                                config.binding.wrappedValue = false
                                activationError = error.localizedDescription
                            }
                        }
                    }
                }) {
                    Circle()
                        .fill(buttonBackgroundColor)
                        .overlay(
                            Image(systemName: config.iconName)
                                .resizable()
                                .scaledToFit()
                                .foregroundColor(buttonForegroundColor)
                                .padding(imagePadding)
                        )
                        .animation(.snappy, value: config.binding.wrappedValue || isEnabled)
                }
                .buttonStyle(PlainButtonStyle())
                .disabled(!isEnabled)
                .frame(width: buttonSize, height: buttonSize)
                .accessibilityLabel(config.name)
                .accessibilityValue(config.binding.wrappedValue ? "Enabled" : "Disabled")
                .accessibilityAddTraits(.isButton)
                .help("\(config.name) tools: \(toolSummary)")

                Text(config.name)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .foregroundColor(isEnabled ? Color.primary : .primary.opacity(0.5))

                if activationError != nil {
                    Button {
                        isWarningExpanded.toggle()
                    } label: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.orange)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(config.name) needs attention")
                    .accessibilityValue(isWarningExpanded ? "Details shown" : "Details hidden")
                    .help(isWarningExpanded ? "Hide details" : "Show details")
                }
            }
            .frame(height: buttonSize)

            if let activationError, isWarningExpanded {
                ServiceActivationWarning(
                    serviceName: config.name,
                    error: activationError,
                    retry: "click the \(config.name) icon again"
                )
                .padding(.leading, buttonSize + 8)
                .padding(.trailing, 4)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 2)
        .task {
            isServiceActivated = await config.isActivated
        }
    }

    private var buttonBackgroundColor: Color {
        if config.binding.wrappedValue {
            return config.color.opacity(isEnabled ? 1.0 : 0.4)
        } else {
            return Color(NSColor.controlColor)
                .opacity(isEnabled ? (colorScheme == .dark ? 0.8 : 0.2) : 0.1)
        }
    }

    private var buttonForegroundColor: Color {
        if config.binding.wrappedValue {
            return .white.opacity(isEnabled ? 1.0 : 0.6)
        } else {
            return .primary.opacity(isEnabled ? 0.7 : 0.4)
        }
    }

    private var toolSummary: String {
        config.service.tools
            .map { $0.annotations.title ?? $0.name }
            .joined(separator: ", ")
    }
}

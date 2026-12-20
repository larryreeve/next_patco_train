import SwiftUI

struct FeedbackView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var category = "Suggestion"
    @State private var message = ""
    @State private var problemMessage = ""
    @State private var diagnosticsGenerated = false
    @State private var diagnostics = ""
    @State private var affectedSurface = "App"
    private var isProblem: Bool { category == "Report a problem" }
    private var currentMessage: String { isProblem ? problemMessage : message }
    private var messageBinding: Binding<String> {
        Binding(get: { currentMessage }, set: { if isProblem { problemMessage = $0 } else { message = $0 } })
    }
    @State private var sending = false
    @State private var sent = false
    @State private var error: String?
    @State private var confirmDiscard = false
    private var trimmedMessage: String { currentMessage.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var canSend: Bool {
        !sending && !trimmedMessage.isEmpty && currentMessage.count <= 3000
            && (!isProblem || diagnostics.count <= 20000)
    }

    var body: some View {
        NavigationStack {
            Group {
                if sent {
                    VStack(spacing: 20) {
                        Image(systemName: "checkmark.circle")
                            .font(.system(size: 44)).foregroundStyle(Color.patcoWine)
                        Text("Thanks for your feedback").font(.title2.weight(.semibold))
                            .accessibilityIdentifier("feedback.success")
                        Text("Your ideas help improve Next PATCO Train.").foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.center).padding(24)
                    .patcoBrandedPanel()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Form {
                        PATCOBrandedSection {
                            Picker("Feedback type", selection: $category) {
                                ForEach(["Suggestion", "Report a problem", "Something else"], id: \.self) { Text($0) }
                            }.accessibilityIdentifier("feedback.category")
                            if isProblem {
                                Picker("Where did it happen?", selection: $affectedSurface) {
                                    ForEach(["App", "Home Screen widget", "Lock Screen widget", "Live Activity"], id: \.self) { Text($0) }
                                }
                                Text("What happened, what did you expect, and approximately when?")
                                    .patcoMenuDescription()
                            }
                            TextField("Your feedback", text: messageBinding,
                                      prompt: Text("Share your feedback.").foregroundColor(.secondary), axis: .vertical)
                                .lineLimit(isProblem ? 12...24 : 6...12)
                                .accessibilityLabel("Your feedback")
                                .accessibilityIdentifier("feedback.message")
                            Text("\(currentMessage.count) / 3,000 characters").patcoMenuDescription()
                        } header: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("What could work better?")
                                    .font(.headline)
                                    .foregroundStyle(.white)
                                Text("Share a suggestion or report a problem.")
                                    .patcoMenuDescription(color: .white.opacity(0.86))
                            }
                            .fixedSize(horizontal: false, vertical: true)
                        }
                        if isProblem {
                            PATCOBrandedSection {
                                DisclosureGroup("Review attached diagnostics") {
                                    TextField("Diagnostics", text: $diagnostics, axis: .vertical)
                                        .lineLimit(6...12)
                                        .font(.footnote.monospaced())
                                }
                                .disclosureGroupStyle(PATCODisclosureStyle())
                                if diagnostics.count > 20000 {
                                    Text("Please keep diagnostics under 20,000 characters.").foregroundStyle(.red)
                                }
                            } header: { Text("Diagnostics") } footer: {
                                Text("You can edit or remove these details. They do not count toward your message limit.")
                            }
                        }
                        PATCOBrandedSection {
                            if let error {
                                Text(error).foregroundStyle(.red).accessibilityIdentifier("feedback.error")
                            }
                            if currentMessage.count > 3000 {
                                Text("Please keep your feedback under 3,000 characters.").foregroundStyle(.secondary)
                            }
                            Text(isProblem ? "Your message, route, and visible schedule diagnostics are sent to the developer. Diagnostics omit coordinates, trip history, and Bluetooth identifiers." : "App and iOS versions are included to help improve your experience.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .scrollDismissesKeyboard(.immediately)
                    .scrollContentBackground(.hidden)
                    .listSectionSpacing(16)
                    .disabled(sending)
                }
            }
            .navigationTitle(sent ? "Send feedback" : "Feedback")
            .navigationBarTitleDisplayMode(.inline)
            .task(id: category) {
                guard isProblem, !diagnosticsGenerated else { return }
                let snapshot = await SharedTripState.currentAsync()
                let specialSchedules = try? SpecialScheduleSnapshotStore.shared.read()
                guard !Task.isCancelled else { return }
                let info = Bundle.main.infoDictionary ?? [:]
                let version = "\(info["CFBundleShortVersionString"] as? String ?? "Unknown") (\(info["CFBundleVersion"] as? String ?? "Unknown"))"
                diagnostics = FeedbackDiagnostics.report(version: version,
                    osVersion: UIDevice.current.systemVersion, snapshot: snapshot, now: Date(),
                    specialSchedules: specialSchedules)
                diagnostics += "\nDevice: \(UIDevice.current.model)\nLow Power Mode: \(ProcessInfo.processInfo.isLowPowerModeEnabled ? "Yes" : "No")\nTime zone: \(TimeZone.current.identifier)"
                diagnosticsGenerated = true
            }
            .modifier(PATCOBrandedTabSurface())
            .toolbar {
                if sent {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                            .buttonStyle(PATCOToolbarButtonStyle.done)
                    }.patcoFlatToolbar()
                } else {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            Task { await submit() }
                        } label: {
                            if sending { ProgressView() } else { Text("Send") }
                        }
                        .buttonStyle(PATCOToolbarButtonStyle.done)
                        .disabled(!canSend)
                        .accessibilityLabel(sending ? "Sending feedback" : "Send feedback")
                        .accessibilityIdentifier("feedback.send")
                    }.patcoFlatToolbar()
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Cancel") {
                            if trimmedMessage.isEmpty { dismiss() }
                            else { confirmDiscard = true }
                        }.disabled(sending)
                        .buttonStyle(PATCOToolbarButtonStyle())
                    }.patcoFlatToolbar()
                }
            }
            .interactiveDismissDisabled(sending || (!sent && !trimmedMessage.isEmpty))
            .patcoDialog("Discard your feedback?", isPresented: $confirmDiscard,
                         message: "Your message has not been sent.", confirm: "Discard feedback",
                         destructive: true, cancel: "Keep editing", action: { dismiss() })
        }
        .tint(Color.patcoWine)
        .environment(\.colorScheme, .light)
        .presentationBackground(Color.patcoHeader)
    }

    @MainActor private func submit() async {
        guard canSend else { return }
        sending = true
        error = nil
        defer { sending = false }
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "Unknown"
        let build = info["CFBundleVersion"] as? String ?? "Unknown"
        do {
            let body = isProblem ? trimmedMessage + "\n\nAffected surface: \(affectedSurface)\n\n" + diagnostics : trimmedMessage
            try await FeedbackClient().send(FeedbackSubmission(category: category, message: body,
                appVersion: "\(version) (\(build))", iosVersion: UIDevice.current.systemVersion))
            sent = true
        } catch {
            self.error = "Your feedback could not be sent. Please try again. Your message is still here."
        }
    }
}

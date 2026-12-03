import SwiftUI

struct FeedbackView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var category = "Suggestion"
    @State private var message = ""
    @State private var sending = false
    @State private var sent = false
    @State private var error: String?
    @State private var confirmDiscard = false
    private var trimmedMessage: String { message.trimmingCharacters(in: .whitespacesAndNewlines) }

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
                        Button("Done") { dismiss() }.buttonStyle(.borderedProminent)
                    }
                    .multilineTextAlignment(.center).padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Form {
                        Section {
                            Text("What could work better? Share a suggestion or report a problem.")
                        }
                        Section {
                            Picker("Feedback type", selection: $category) {
                                ForEach(["Suggestion", "Report a problem", "Something else"], id: \.self) { Text($0) }
                            }.accessibilityIdentifier("feedback.category")
                            TextField("Share your feedback.", text: $message, axis: .vertical)
                                .lineLimit(6...12)
                                .accessibilityLabel("Your feedback")
                                .accessibilityIdentifier("feedback.message")
                        } header: { Text("Your feedback").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).textCase(nil) }
                        Section {
                            if let error {
                                Text(error).foregroundStyle(.red).accessibilityIdentifier("feedback.error")
                            }
                            if message.count > 3000 {
                                Text("Please keep your feedback under 3,000 characters.").foregroundStyle(.secondary)
                            }
                            Button {
                                Task { await submit() }
                            } label: {
                                HStack {
                                    if sending { ProgressView() }
                                    Text(sending ? "Sending..." : "Send feedback")
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .foregroundStyle(.white)
                                .background(sending || trimmedMessage.isEmpty || message.count > 3000
                                            ? Color(uiColor: .systemGray5) : Color.patcoWine, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .disabled(sending || trimmedMessage.isEmpty || message.count > 3000)
                            .accessibilityIdentifier("feedback.send")
                        } footer: {
                            Text("App and iOS versions are included to help improve your experience.")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .scrollDismissesKeyboard(.immediately)
                    .scrollContentBackground(.hidden)
                    .background(Color(uiColor: .systemGroupedBackground))
                    .listSectionSpacing(16)
                    .disabled(sending)
                }
            }
            .navigationTitle("Send feedback")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color(uiColor: .systemBackground), for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                if !sent {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            if trimmedMessage.isEmpty { dismiss() }
                            else { confirmDiscard = true }
                        }.disabled(sending)
                    }
                }
            }
            .interactiveDismissDisabled(sending || (!sent && !trimmedMessage.isEmpty))
            .alert("Discard your feedback?", isPresented: $confirmDiscard) {
                Button("Discard feedback", role: .destructive) { dismiss() }
                Button("Keep editing", role: .cancel) { }
            } message: {
                Text("Your message has not been sent.")
            }
        }
        .tint(Color.patcoWine)
    }

    @MainActor private func submit() async {
        guard !sending, !trimmedMessage.isEmpty, message.count <= 3000 else { return }
        sending = true
        error = nil
        defer { sending = false }
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "Unknown"
        let build = info["CFBundleVersion"] as? String ?? "Unknown"
        do {
            try await FeedbackClient().send(FeedbackSubmission(category: category, message: trimmedMessage,
                appVersion: "\(version) (\(build))", iosVersion: UIDevice.current.systemVersion))
            sent = true
        } catch {
            self.error = "Your feedback could not be sent. Please try again. Your message is still here."
        }
    }
}

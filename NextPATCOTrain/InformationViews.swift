import CoreLocation
import Combine
import MapKit
import PDFKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WidgetKit

struct PATCOTextAlerts: View {
    @State private var showPDF = false
    @State private var copiedKeyword: String?
    @State private var showSource = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("PATCO text alerts", systemImage: "message.fill")
                .patcoMenuTitle()
                .accessibilityAddTraits(.isHeader)
            Text("Get texts from PATCO about service disruptions and station outages.")
                .patcoMenuDescription()
            DisclosureGroup("Sign up for text alerts") {
                VStack(alignment: .leading, spacing: 10) {
                    signup(interactive: true)
                    Link("Open Messages", destination: URL(string: "sms:888777")!)
                        .buttonStyle(PATCOPrimaryButtonStyle())
                }
                .padding(.vertical, 8)
                .foregroundStyle(Color.patcoSurfaceText)
            }
            PATCOSectionRule()
            DisclosureGroup("Manage or unsubscribe") {
                unsubscribe
                    .foregroundStyle(Color.patcoSurfaceText)
                    .padding(.vertical, 8)
            }
            PATCOSectionRule()
            Button { showPDF = true } label: {
                HStack {
                    Text("PATCO alert instructions (PDF)")
                    Spacer(minLength: 4)
                    Image(systemName: "doc.text").accessibilityHidden(true)
                }
                .patcoMenuTitle()
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .font(.callout)
        .foregroundStyle(Color.patcoAccent)
        .disclosureGroupStyle(PATCODisclosureStyle())
        .tint(Color.patcoAccent)
        .fixedSize(horizontal: false, vertical: true)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .patcoBrandedPanel()
        .sheet(isPresented: $showPDF) {
            NavigationStack {
                AlertInstructionsPDF(content: guide)
                    .navigationTitle("Text alerts")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            PATCOCloseButton(label: "Close alert instructions") { showPDF = false }
                        }.patcoFlatToolbar()
                    }
                    .safeAreaInset(edge: .bottom) {
                        Button("Visit PATCO website") { showSource = true }
                            .buttonStyle(PATCOPrimaryButtonStyle())
                            .padding()
                    }
                    .modifier(PATCOBrandedTabSurface())
            }
            .sheet(isPresented: $showSource) {
                SafariView(url: URL(string: "https://ridepatco.org/schedules/enotification.asp")!)
            }
        }
    }

    @ViewBuilder private func signup(interactive: Bool) -> some View {
        Text("Text each keyword separately to **888777**. Wait for a confirmation for each one.")
        Text("Train delays of 10 minutes or more").bold()
        keyword("PATCO", "Weekdays, 6:30 AM to 7 PM", interactive)
        keyword("PATCONIGHT", "Weeknights, 7 PM to 6:30 AM", interactive)
        keyword("PATCOWEEKEND", "Friday 7 PM to Monday 6:30 AM", interactive)
        keyword("PATCOSTATION", "Parking, elevator and escalator alerts", interactive)
        Text("Carrier messaging rates may apply.").font(.footnote)
    }

    private var unsubscribe: Text {
        Text("Text **STOP** to **888777** to cancel all categories. To change your alerts, sign up again with just the keywords you want.")
    }

    private var guide: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("PATCO text alerts").patcoMenuTitle()
            signup(interactive: false)
            Text("Manage or unsubscribe").font(.headline).foregroundStyle(Color.patcoWine)
            unsubscribe
        }
        .padding(22)
        .frame(width: 375, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .environment(\.colorScheme, .light)
        .dynamicTypeSize(.large)
    }

    private func keyword(_ code: String, _ detail: String, _ interactive: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            let name = Text(code).bold().textSelection(.enabled)
            if interactive {
                let copy = Button {
                    UIPasteboard.general.string = code
                    copiedKeyword = code
                } label: {
                    Image(systemName: copiedKeyword == code ? "checkmark" : "doc.on.doc")
                        .foregroundStyle(Color.patcoWine)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Copy \(code) for \(code == "PATCOSTATION" ? detail : "train delays, " + detail)")
                .task(id: copiedKeyword) {
                    guard copiedKeyword == code else { return }
                    try? await Task.sleep(for: .seconds(2))
                    if !Task.isCancelled { copiedKeyword = nil }
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 0) { name; copy }
                    VStack(alignment: .leading, spacing: 0) { name; copy }
                }
            } else {
                name
            }
            Text(detail).font(.footnote)
        }
    }
}

private struct AlertInstructionsPDF<Content: View>: UIViewRepresentable {
    let content: Content

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        ImageRenderer(content: content).render { size, draw in
            let data = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: size)).pdfData { page in
                page.beginPage()
                page.cgContext.translateBy(x: 0, y: size.height)
                page.cgContext.scaleBy(x: 1, y: -1)
                draw(page.cgContext)
            }
            view.document = PDFDocument(data: data)
        }
        view.autoScales = true
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {}
}

private enum ScheduleVersionText {
    // Read only the packaged metadata, even when the active store uses a download.
    private struct Header: Decodable {
        let feed: [String: String]
    }

    static let bundled: String = {
        guard let url = Bundle.main.url(forResource: "patco_schedule", withExtension: "json"),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let header = try? JSONDecoder().decode(Header.self, from: data) else {
            return "Unavailable"
        }
        return formatted(header.feed["feed_version"])
    }()

    static func formatted(_ version: String?) -> String {
        guard let version, !version.isEmpty else { return "Unavailable" }
        return "v\(version)"
    }
}

struct AboutView: View {
    @State private var isAboutExpanded = true
    @EnvironmentObject private var upgradePolicy: UpgradePolicyController
    @Environment(\.openURL) private var openURL
    let savedRouteStore: SavedRouteStore

    let stations: [Station]
    let locationProvider: LocationProvider
    let openStationDirections: (Station, StationTravelMode) -> Void
    let locationAuthorizationStatus: CLAuthorizationStatus
    let scheduleFeedEndDate: Date?
    let scheduleFeedVersion: String?
    let scheduleFeedLastCheckedAt: Date?
    let onRequestLocation: () -> Void
    let onReloadSchedule: (@escaping @MainActor (PATCOGTFSUpdateService.UpdateStage) -> Void) async -> String
    let onOpenURL: (URL) -> Void

    var onSpecialSchedulesChecked: () -> Void = {}

    @AppStorage("gtfsLastUpdateFailed", store: UserDefaults(suiteName: "group.com.rhome.patconext"))
    private var regularCheckFailed = false
    @State private var regularUnavailable = false
    @State private var specialDay: SpecialScheduleSnapshot.Day?
    @State private var checkingSpecials = false
    @State private var failedSpecialAttempt: Date?
    @State private var scheduleReloadStage: PATCOGTFSUpdateService.UpdateStage?
    @State private var showDiagnostics = false
    @State private var showLiveLocationDiagnostics = false
    @State private var showsStations = false
    @State private var showsFeedback = false
    @State private var showsTrackingAccuracy = false
    @State private var showsTravelSafety = false

    private var informationTitle: some View {
        Text("Information")
            .font(.headline)
            .foregroundStyle(.white)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("information.title")
            .onTapGesture(count: 5) {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showDiagnostics.toggle()
                }
            }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                VStack(spacing: 0) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                        if showDiagnostics {
                            VStack(alignment: .leading, spacing: 8) {
                                Label("Diagnostics", systemImage: "waveform.path.ecg")
                                    .font(.headline)
                                    .foregroundStyle(Color.patcoSurfaceText)
                                    .accessibilityIdentifier("information.diagnostics.title")

                                PATCOSectionRule()
                                NavigationLink {
                                    versionDetails
                                } label: {
                                    diagnosticsRow("Version information", systemImage: "info.circle")
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("diagnostics.versionInformation")

                                PATCOSectionRule()
                                diagnosticsHeading("Diagnostic collection")
                                DiagnosticCollectionControls()
                                PATCOSectionRule()
                                diagnosticsHeading("Activity")
                                NavigationLink {
                                    WidgetDiagnosticsView(isArrivalLog: true)
                                } label: {
                                    diagnosticsRow("Arrival activity", systemImage: "location.magnifyingglass")
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("diagnostics.arrivalActivity")
                                NavigationLink {
                                    WidgetRefreshHealthView()
                                } label: {
                                    diagnosticsRow("Widget Refresh Health", systemImage: "chart.bar")
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("diagnostics.widgetRefreshHealth")
                                NavigationLink {
                                    WidgetDiagnosticsView()
                                } label: {
                                    diagnosticsRow("Widget activity", systemImage: "list.bullet.rectangle")
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("diagnostics.widgetActivity")
                                Text("Arrival exports include location history. Widget activity omits coordinates.")
                                    .patcoMenuDescription()
                                    .foregroundStyle(Color.patcoSurfaceText.opacity(0.72))
                                    .fixedSize(horizontal: false, vertical: true)

                                PATCOSectionRule()
                                diagnosticsHeading("Live tools")
                                Button {
                                    showLiveLocationDiagnostics = true
                                } label: {
                                    diagnosticsRow("Location map", systemImage: "location.circle")
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("diagnostics.locationMap")
                                .fullScreenCover(isPresented: $showLiveLocationDiagnostics) {
                                    NavigationStack {
                                        LocationDiagnosticsView(stations: stations)
                                    }
                            .environment(\.colorScheme, .light)
                                }
                                #if PATCO_BLUETOOTH_ENABLED
                                if BluetoothReleaseAvailability.isEnabled {
                                NavigationLink {
                                    BluetoothSurveyView(stations: stations)
                                } label: {
                                    diagnosticsRow("Bluetooth & cellular survey", systemImage: "antenna.radiowaves.left.and.right")
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("diagnostics.bluetoothSurvey")
                                NavigationLink {
                                    BluetoothLearningView()
                                } label: {
                                    diagnosticsRow("Bluetooth Station Learning", systemImage: "waveform")
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("diagnostics.bluetoothLearning")
                                }
                                #endif

                                PATCOSectionRule()
                                diagnosticsHeading("Reports")
                                ForEach(DiagnosticReportKind.allCases) { kind in
                                    NavigationLink {
                                        DiagnosticReportView(kind: kind)
                                    } label: {
                                        diagnosticsRow(kind.rawValue, systemImage: kind.symbol)
                                    }
                                    .buttonStyle(.plain)
                                }
                                if SavedRoutesFeature.isAvailable {
                                    PATCOSectionRule()
                                    diagnosticsHeading("Experimental features")
                                    Toggle("Enable saved routes", isOn: Binding(
                                        get: { savedRouteStore.shortcutsEnabled },
                                        set: { savedRouteStore.setShortcutsEnabled($0) }))
                                        .font(.callout)
                                        .foregroundStyle(Color.patcoSurfaceText)
                                        .tint(Color.patcoAccent)
                                        .frame(minHeight: 44)
                                }
                                PATCOSectionRule()
                                diagnosticsHeading("Build")
                                Text("Built: \(buildTimestampText)")
                                    .patcoMenuDescription()
                                    .foregroundStyle(Color.patcoSurfaceText.opacity(0.72))
                                    .fixedSize(horizontal: false, vertical: true)
                                    .textSelection(.enabled)
                            }
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .patcoBrandedPanel()
                            .transition(.opacity.combined(with: .move(edge: .top)))
                        }

                        DisclosureGroup(isExpanded: $isAboutExpanded) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Next PATCO Train").font(.headline)
                                Text(versionText).font(.footnote).monospacedDigit()
                                    .foregroundStyle(Color.patcoCharcoal.opacity(0.74))
                                Text("This unofficial schedule app is not affiliated with or endorsed by PATCO or the Delaware River Port Authority.")
                                    .font(.callout)
                                Text("Train times come from published PATCO schedules, not live arrivals.")
                                    .font(.callout)
                            }
                            .foregroundStyle(Color.patcoSurfaceText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        } label: {
                            Text("About").patcoMenuTitle().accessibilityAddTraits(.isHeader)
                        }
                        .disclosureGroupStyle(PATCODisclosureStyle())
                        .tint(Color.patcoAccent)
                        .padding(.horizontal, 14)
                        .patcoBrandedPanel()

                        VStack(spacing: 8) {
                            aboutActionRow(
                                title: "Station information",
                                subtitle: "Station map, details and accessibility",
                                systemImage: "map"
                            ) {
                                showsStations = true
                            }
                            .accessibilityIdentifier("information.stations")
                            .sheet(isPresented: $showsStations) {
                                NearbyStationsView(stations: stations,
                                    locationProvider: locationProvider,
                                    requestLocation: onRequestLocation,
                                    openDirections: openStationDirections)
                            }
                        }
                        .patcoMenuPanel()

                        Text("Official resources")
                            .patcoSectionHeading()
                        VStack(spacing: 8) {
                            aboutLinkRow(
                                title: "Official PATCO website",
                                subtitle: "Schedules and service information",
                                systemImage: "safari",
                                url: URL(string: "https://www.ridepatco.org/")!
                            )

                            aboutLinkRow(
                                title: "@ridepatco on X",
                                subtitle: "Check recent posts from PATCO",
                                systemImage: "bubble.left.and.text.bubble.right.fill",
                                url: URL(string: "https://x.com/ridepatco")!,
                                opensExternally: true
                            )
                            .accessibilityIdentifier("information.patcoOnX")
                        }
                        .patcoMenuPanel()
                        PATCOTextAlerts()

                        Text("Help")
                            .patcoSectionHeading()
                        VStack(alignment: .leading, spacing: 0) {
                            DisclosureGroup {
                                Text("The app automatically selects Car or Walk based on your distance from the station and the time before departure. Tap Car or Walk to override that choice for this starting station for up to 3 hours.")
                                    .font(.callout)
                                    .foregroundStyle(Color.patcoSurfaceText.opacity(0.72))
                                    .fixedSize(horizontal: false, vertical: true)

                                Text("By default, leave-by estimates include 2 minutes to reach the platform on foot or 3 minutes to park and reach the platform by car. In Departure Details, edit the time at the station to customize both allowances for your route.")
                                    .font(.callout)
                                    .foregroundStyle(Color.patcoSurfaceText.opacity(0.72))
                                    .fixedSize(horizontal: false, vertical: true)

                                if let locationActionTitle {
                                    Button(locationActionTitle) {
                                        performLocationAction()
                                    }
                                    .font(.subheadline.weight(.semibold))
                                    .buttonStyle(PATCOSecondaryButtonStyle())
                                    .tint(Color.patcoAccent)
                                }
                            } label: {
                                Label("Getting to your train", systemImage: "figure.walk.motion")
                            }
                            .tint(Color.patcoAccent)
                            PATCOSectionRule()
                            DisclosureGroup {
                                Text("Touch and hold an empty area of your Home Screen. Tap Edit, then Add Widget. Search for Next PATCO Train, choose a size, then tap Add Widget and Done.")
                                    .font(.callout)
                                    .foregroundStyle(Color.patcoSurfaceText.opacity(0.72))
                                    .fixedSize(horizontal: false, vertical: true)

                                Text("iOS decides when the widget refreshes. If your travel estimate expires, the widget can still show scheduled departures. Open the app for a fresh estimate.")
                                    .font(.callout)
                                    .foregroundStyle(Color.patcoSurfaceText.opacity(0.72))
                                    .fixedSize(horizontal: false, vertical: true)
                            } label: {
                                Label("Add the Home Screen widget", systemImage: "plus.square.on.square")
                                    .accessibilityAddTraits(.isHeader)
                            }
                            .tint(Color.patcoAccent)
                            PATCOSectionRule()
                            DisclosureGroup {
                                Text("Touch and hold your Lock Screen, then tap Customize. Tap Add Widgets below the clock, select Next PATCO Train, and tap the rectangular widget. Close the widget picker, then tap Done.")
                                    .font(.callout)
                                    .foregroundStyle(Color.patcoSurfaceText.opacity(0.72))
                                    .fixedSize(horizontal: false, vertical: true)

                                Text("The widget shows upcoming scheduled trains. For one train’s scheduled times, open Departure Details and tap Show schedule on Lock Screen.")
                                    .font(.callout)
                                    .foregroundStyle(Color.patcoSurfaceText.opacity(0.72))
                                    .fixedSize(horizontal: false, vertical: true)
                            } label: {
                                Label("Add the Lock Screen widget", systemImage: "plus.square.on.square")
                                    .accessibilityAddTraits(.isHeader)
                            }
                            .tint(Color.patcoAccent)
                            PATCOSectionRule()
                            DisclosureGroup {
                                Text("A regular timetable check is good for the rest of the day. A check for today’s special schedules is good for 15 minutes. When a check expires, tap the refresh arrow next to that schedule to check again.")
                                    .font(.subheadline)
                                    .foregroundStyle(Color.patcoSurfaceText.opacity(0.72))
                                    .fixedSize(horizontal: false, vertical: true)

                                Text("Not verified doesn’t necessarily mean the timetable has expired. The validity date shows the last day the regular timetable covers.")
                                    .font(.subheadline)
                                    .foregroundStyle(Color.patcoSurfaceText.opacity(0.72))
                                    .fixedSize(horizontal: false, vertical: true)
                            } label: {
                                Label("Schedule checks and expiration", systemImage: "arrow.clockwise")
                            }
                            .tint(Color.patcoAccent)
                            PATCOSectionRule()
                            DisclosureGroup {
                                Text("Create a personal shortcut in the Shortcuts app using the Get Next PATCO Trains action, then give it a phrase such as \"What are the next PATCO trains?\"")
                                    .font(.callout)
                                    .foregroundStyle(Color.patcoSurfaceText.opacity(0.72))
                                    .fixedSize(horizontal: false, vertical: true)
                            } label: {
                                Label("Siri shortcut", systemImage: "sparkles")
                            }
                            .tint(Color.patcoAccent)
                        }
                        .disclosureGroupStyle(PATCODisclosureStyle())
                        .padding(.horizontal, 14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .patcoBrandedPanel()

                        Text("Feedback")
                            .patcoSectionHeading()
                        VStack(spacing: 8) {
                            aboutLinkRow(
                                title: "Write a review",
                                subtitle: "Share your experience on the App Store",
                                systemImage: "star.bubble",
                                url: URL(string: "https://apps.apple.com/app/id6807586066?action=write-review")!,
                                opensExternally: true
                            )
                            .accessibilityIdentifier("information.writeReview")
                            aboutActionRow(title: "Send feedback",
                                           subtitle: "Share a suggestion or report a problem",
                                           systemImage: "bubble.left.and.text.bubble.right") {
                                showsFeedback = true
                            }
                            .accessibilityIdentifier("information.feedback")
                            .sheet(isPresented: $showsFeedback) { FeedbackView() }
                        }
                        .patcoMenuPanel()

                        Text("Travel information")
                            .patcoSectionHeading()
                        VStack(alignment: .leading, spacing: 0) {
                            DisclosureGroup(isExpanded: $showsTravelSafety) {
                                VStack(alignment: .leading, spacing: 12) {
                                    Text("Schedules, arrival estimates, travel times, and predictions about which trains you can make may be inaccurate, delayed, or unavailable. Estimates are not guarantees. Check official PATCO schedules, service alerts, and station announcements before traveling.")
                                    Text("Station accessibility information does not confirm current elevator availability. Verify accessibility arrangements with PATCO. Do not interact with the app while driving.")
                                }
                                .font(.callout)
                                .foregroundStyle(Color.patcoSurfaceText.opacity(0.72))
                                .padding(.top, 8)
                            } label: {
                                Label("Travel, accessibility & safety", systemImage: "exclamationmark.shield")
                            }
                            .tint(Color.patcoAccent)
                            .accessibilityIdentifier("information.travelSafety")

                            PATCOSectionRule()

                            DisclosureGroup(isExpanded: $showsTrackingAccuracy) {
                                Text("Trip tracking uses your phone's location and published schedules. GPS may be limited underground, so station progress and arrival times may be estimated or delayed. Always check station signs and train announcements, and confirm your stop before exiting.")
                                    .font(.callout)
                                    .foregroundStyle(Color.patcoSurfaceText.opacity(0.72))
                                    .padding(.top, 8)
                            } label: {
                                Label("Tracking accuracy", systemImage: "location.magnifyingglass")
                            }
                            .tint(Color.patcoAccent)
                            .accessibilityIdentifier("information.trackingAccuracy")
                        }
                        .padding(.horizontal, 14)
                        .disclosureGroupStyle(PATCODisclosureStyle())
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .patcoBrandedPanel()

                        Text("App information")
                            .patcoSectionHeading()
                        VStack(alignment: .leading, spacing: 10) {
                            Label("Schedule status", systemImage: "calendar")
                                .patcoMenuTitle()

                            scheduleChecks
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .patcoBrandedPanel()

                        VStack(alignment: .leading, spacing: 10) {
                            Label("Privacy", systemImage: "hand.raised.fill")
                                .patcoMenuTitle()

                            NavigationLink {
                                PrivacyPolicyView()
                            } label: {
                                Label("Privacy Policy", systemImage: "doc.text")
                                    .patcoMenuTitle()
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .patcoBrandedPanel()

                        VStack(alignment: .leading, spacing: 10) {
                            Label("Open source software", systemImage: "shippingbox.fill")
                                .patcoMenuTitle()

                            VStack(alignment: .leading, spacing: 3) {
                                Text("ZIPFoundation 0.9.20")
                                    .font(.callout.weight(.semibold))
                                    .foregroundStyle(Color.patcoSurfaceText)

                                Text("Copyright © 2017–2025 Thomas Zoechling")
                                    .patcoMenuDescription()
                            }

                            NavigationLink {
                                OpenSourceLicenseView()
                            } label: {
                                Label("View MIT license", systemImage: "doc.text")
                                    .patcoMenuTitle()
                            }
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .patcoBrandedPanel()
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 12)
                        .padding(.bottom, 28)
                    }
                    .scrollIndicators(.visible)
                }
            }
            .navigationTitle("Information")
            .toolbar {
                ToolbarItem(placement: .principal) { informationTitle }
            }
            .modifier(PATCOBrandedTabSurface())
        }
        .foregroundStyle(Color.patcoSurfaceText)
        .tint(Color.patcoWine)
        .environment(\.colorScheme, .light)
    }

    private var versionDetails: some View {
        List {
            PATCOBrandedSection("Installed app") {
                Text("Current: \(versionText)")
                    .accessibilityIdentifier("diagnostics.currentVersion")
                Text("Built: \(buildTimestampText)")
            }
            PATCOBrandedSection("Regular timetable") {
                Text("Active feed version: \(ScheduleVersionText.formatted(scheduleFeedVersion))")
                Text("Bundled feed version: \(ScheduleVersionText.bundled)")
            }
            PATCOBrandedSection("Upgrade policy") {
                if let rule = upgradePolicy.configuredRule {
                    Text("Minimum: \(rule.minimumSupportedVersion) (Build \(rule.minimumSupportedBuild))")
                        .accessibilityIdentifier("diagnostics.minimumVersion")
                    Text("Force upgrade: \(rule.enforcementEnabled ? "Enabled" : "Disabled")")
                } else {
                    Text(upgradePolicy.isChecking ? "Minimum: Checking..." : "Minimum: Unavailable")
                    Text("Force upgrade: Policy not available")
                }
                Text("Would require upgrade if enabled: \(upgradePolicy.wouldRequireUpdate.map { $0 ? "Yes" : "No" } ?? "Unavailable")")
                    .accessibilityIdentifier("diagnostics.wouldRequireUpgrade")
            }
            PATCOBrandedSection("Policy source") {
                Link(UpgradePolicyController.policyURL.absoluteString,
                     destination: UpgradePolicyController.policyURL)
                    .font(.footnote)
                    .accessibilityIdentifier("diagnostics.policySource")
            }
        }
        .textSelection(.enabled)
        .navigationTitle("Version information")
        .scrollContentBackground(.hidden)
        .modifier(PATCOBrandedTabSurface())
    }

    private var buildTimestampText: String {
        guard let url = Bundle.main.url(forResource: "BuildTimestamp", withExtension: "txt"),
              let value = try? String(contentsOf: url, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return "Unavailable" }
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = TimeZone(secondsFromGMT: 0)
        parser.dateFormat = "yyyy-MM-dd HH:mm:ss 'UTC'"
        guard let timestamp = parser.date(from: value) else { return "Unavailable" }
        let formatter = DateFormatter()
        formatter.locale = .autoupdatingCurrent
        formatter.timeZone = .autoupdatingCurrent
        formatter.setLocalizedDateFormatFromTemplate("yyyyMMMdjmmssz")
        return formatter.string(from: timestamp)
    }

    private var versionText: String {
        guard let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else {
            return "Version unavailable"
        }

        guard let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              !build.isEmpty else {
            return "Version \(version)"
        }

        return "Version \(version) (Build \(build))"
    }

    private var scheduleFeedIsExpired: Bool {
        guard let scheduleFeedEndDate else { return true }
        return Date() >= (PATCOClock.calendar.date(byAdding: .day, value: 1, to: scheduleFeedEndDate) ?? scheduleFeedEndDate)
    }

    private var scheduleFeedValidityDateText: String {
        guard let scheduleFeedEndDate else {
            return "Unavailable"
        }
        return scheduleFeedEndDate.formatted(Date.FormatStyle(timeZone: PATCOClock.calendar.timeZone)
            .month(.defaultDigits).day(.defaultDigits).year())
    }

    private var scheduleChecks: some View {
        TimelineView(.everyMinute) { context in
            let now = Date()
            let calendar = PATCOClock.calendar
            let regularFresh = scheduleFeedLastCheckedAt.map {
                calendar.isDate($0, inSameDayAs: now) && $0 <= now
            } ?? false
            let regularVerified = regularFresh && !regularCheckFailed && !regularUnavailable && !scheduleFeedIsExpired
            let specialTime = specialDay?.lastSuccessAt
            let specialVerified = specialDay?.failed == false &&
                (specialTime ?? .distantPast) > (failedSpecialAttempt ?? .distantPast) &&
                SpecialScheduleRefreshPolicy.isRecent(specialTime, now: now,
                    interval: SpecialScheduleRefreshPolicy.todayAppInterval)

            VStack(alignment: .leading, spacing: 8) {
                checkStatus("Regular timetable", last: scheduleFeedLastCheckedAt,
                            verified: regularVerified, checking: scheduleReloadStage != nil,
                            failed: regularCheckFailed || regularUnavailable) {
                    scheduleReloadStage = .checkingSource
                    Task {
                        let message = await onReloadSchedule { scheduleReloadStage = $0 }
                        regularUnavailable = message.hasPrefix("Unable")
                        scheduleReloadStage = nil
                    }
                }

                PATCOSectionRule()
                checkStatus("Special schedules", last: specialTime, verified: specialVerified,
                            checking: checkingSpecials, failed: specialDay?.failed == true ||
                                (failedSpecialAttempt ?? .distantPast) > (specialTime ?? .distantPast)) {
                    checkingSpecials = true
                    Task {
                        let date = Date()
                        let result = await SharedSpecialScheduleCache.refreshIfNeeded(
                            from: date, calendar: calendar, force: true,
                            refreshInterval: SpecialScheduleRefreshPolicy.todayAppInterval)
                        failedSpecialAttempt = result.selectedDateFailed ? date : nil
                        await loadSpecialDay()
                        checkingSpecials = false
                        onSpecialSchedulesChecked()
                    }
                }

                PATCOSectionRule()
                Group {
                    if scheduleFeedEndDate == nil {
                        Text("Regular timetable validity date unavailable")
                    } else if scheduleFeedIsExpired {
                        Label("Regular timetable expired on \(scheduleFeedValidityDateText)", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(Color.patcoWine)
                    } else {
                        Text("Regular timetable valid through \(scheduleFeedValidityDateText)")
                    }
                }
                .patcoMenuDescription()
                .accessibilityIdentifier("information.scheduleValidity")
            }
            .task(id: context.date) {
                if !checkingSpecials { await loadSpecialDay() }
            }
        }
    }

    private func loadSpecialDay() async {
        let day = await SharedStorageExecutor.run {
            SharedSpecialScheduleCache.snapshot().days[SpecialScheduleSnapshot.key(Date())]
        }
        guard !Task.isCancelled else { return }
        specialDay = day
    }

    private func checkStatus(_ title: String, last: Date?, verified: Bool, checking: Bool,
                             failed: Bool, refresh: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).patcoMenuTitle()
                if checking {
                    Text("Checking…").patcoMenuDescription()
                } else if verified, let last {
                    Text("Last checked at \(last.formatted(date: .omitted, time: .shortened))")
                        .patcoMenuDescription()
                } else {
                    if failed {
                        Text("Couldn’t check for updates")
                            .font(.footnote)
                            .foregroundStyle(Color.patcoWine)
                    } else {
                        Text("Not verified").patcoMenuDescription()
                    }
                    if let last {
                        Text("Last successful check: \(last.formatted(date: .abbreviated, time: .shortened))")
                            .patcoMenuDescription()
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            Button(action: refresh) {
                PATCORefreshIcon(busy: checking)
                .foregroundStyle(Color.patcoSurfaceText.opacity(0.7))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(checking)
            .accessibilityLabel("Refresh \(title.lowercased())")
        }
    }

    private var locationActionTitle: String? {
        switch locationAuthorizationStatus {
        case .notDetermined:
            return "Enable Location"
        case .denied, .restricted:
            return "Open Location Settings"
        default:
            return nil
        }
    }

    private func performLocationAction() {
        switch locationAuthorizationStatus {
        case .notDetermined:
            onRequestLocation()
        case .denied, .restricted:
            guard let settingsURL = URL(string: UIApplication.openSettingsURLString) else { return }
            openURL(settingsURL)
        default:
            break
        }
    }

    private func diagnosticsHeading(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .foregroundStyle(Color.patcoCharcoal)
            .accessibilityAddTraits(.isHeader)
    }

    private func diagnosticsRow(_ title: String, systemImage: String) -> some View {
        HStack(spacing: 10) {
            Label(title, systemImage: systemImage)
                .patcoMenuTitle()
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            PATCOMenuIndicator(symbol: "chevron.right")
        }
        .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func aboutLinkRow(
        title: String,
        subtitle: String,
        systemImage: String,
        url: URL,
        opensExternally: Bool = false
    ) -> some View {
        aboutActionRow(title: title, subtitle: subtitle, systemImage: systemImage,
                       opensExternally: opensExternally) {
            if opensExternally {
                openURL(url)
            } else {
                onOpenURL(url)
            }
        }
    }

    private func aboutActionRow(
        title: String,
        subtitle: String,
        systemImage: String,
        opensExternally: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            PATCOMenuRow(title: title, icon: systemImage, subtitle: subtitle,
                         opensExternally: opensExternally)
        }
        .buttonStyle(.plain)
    }

}

@MainActor
private final class DiagnosticLocationMonitor: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var location: CLLocation?
    @Published private(set) var status = "Waiting for location"
    @Published private(set) var preciseLocationEnabled = false
    private let manager = CLLocationManager()
    private var active = false

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        manager.distanceFilter = kCLDistanceFilterNone
    }

    func start() {
        active = true
        preciseLocationEnabled = manager.accuracyAuthorization == .fullAccuracy
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            status = "Receiving location updates"
            manager.startUpdatingLocation()
        case .notDetermined:
            status = "Waiting for location permission"
            manager.requestWhenInUseAuthorization()
        case .denied, .restricted:
            status = "Location access is off"
        @unknown default:
            status = "Location access unavailable"
        }
    }

    func stop() {
        active = false
        manager.stopUpdatingLocation()
        status = "Location updates paused"
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor [weak self] in
            guard let self, self.active else { return }
            self.start()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor [weak self] in
            guard let self, self.active,
                  let latest = locations.filter({ CLLocationCoordinate2DIsValid($0.coordinate) })
                    .max(by: { $0.timestamp < $1.timestamp }) else { return }
            self.location = latest
            self.status = "Receiving location updates"
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let message = (error as? CLError)?.code == .denied
            ? "Location access is off" : "Location temporarily unavailable"
        Task { @MainActor [weak self] in
            guard let self, self.active else { return }
            self.status = message
        }
    }
}

#if PATCO_BLUETOOTH_ENABLED
private struct FingerprintFile: Transferable {
    let data: Data
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .json) { (file: FingerprintFile) in file.data }
            .suggestedFileName("PATCO-Station-Fingerprints.json")
    }
}

private struct BluetoothLearningView: View {
    private struct Report: Encodable {
        let version = 4
        let discovery: UndergroundDiscovery.Summary
        let learned: UndergroundFingerprintLearner.Export
        let builtInCounts: [String: Int]
        let activityEnabled: Bool
        let activity: [StationLearningLog.Row]
        let attribution = "Unidentified signals within 60 seconds of scheduled arrival are grouped by nearest stop for review only. Counts are callbacks, not unique devices."
        var franklinEastbound: StationLearningLog.Row? {
            activity.first { $0.station == "Franklin Square" && $0.direction == "eastbound" }
        }
    }
    @State private var report: Report?
    @State private var snapshot: UndergroundFingerprintLearner.Export?
    @State private var file: FingerprintFile?

    var body: some View {
        List {
            if let snapshot, let file, let report {
                PATCOBrandedSection {
                    Text("Built-in fingerprints: \(BluetoothStationEvidence.candidates.count)")
                    Text("Learned fingerprints: \(snapshot.fingerprintCount)")
                    Text("Discovery signals: \(report.discovery.candidates.count)")
                    Text("Promoted signals: \(report.discovery.candidates.filter { !$0.promotions.isEmpty }.count)")
                    ShareLink(item: file, preview: SharePreview("Bluetooth station fingerprints")) {
                        Label("Export fingerprints", systemImage: "square.and.arrow.up")
                    }
                } header: { Text("Summary") } footer: {
                    Text("Includes learning activity, signal hashes, stations, directions, qualifying trip counts, last qualifying dates and conflicts. No trip IDs, device IDs or coordinates.")
                }
                PATCOBrandedSection("Franklin Square · Eastbound") {
                    if let row = report.discovery.builtInReliability.first(where: {
                        $0.station == "Franklin Square" && $0.direction == "eastbound"
                    }) {
                        Text("Built-in detections: \(row.detectedTrips) of \(row.observedOpportunities) observed trips")
                        Text("Missed between confirmed stops: \(row.bracketedMisses)")
                    }
                    Text("Learned signals: \(snapshot.signals.filter { $0.station == "Franklin Square" && $0.direction == "eastbound" }.count)")
                    if let row = report.franklinEastbound {
                        activityDetails(row)
                    } else {
                        Text("No detailed diagnostic counters for this stop.")
                    }
                }
                PATCOBrandedSection("Bluetooth activity") {
                    if !report.activityEnabled {
                        Text("Recording is off. Enable Bluetooth station activity in Diagnostics before your next trip. Learning works with recording off.")
                    }
                    Text(report.attribution).font(.footnote)
                    ForEach(report.activity.indices, id: \.self) { index in
                        let row = report.activity[index]
                        DisclosureGroup("\(row.station) · \(row.direction.capitalized)") {
                            activityDetails(row)
                        }
                    }
                }
                PATCOBrandedSection("Discovery · Last 30 days") {
                    Text("Two independent trips between the same confirmed stops can establish trust for that direction. Sightings alone do not count.").font(.footnote)
                    ForEach(report.discovery.candidates, id: \.sha256Base64) { candidate in
                        DisclosureGroup("\(candidate.sha256Base64.prefix(10)) · \(candidate.status)") {
                            Text(candidate.surveyedFormat ? "Surveyed format" : "Other format · \(candidate.payloadBytes) bytes")
                            ForEach(candidate.independentTripsByDirection.keys.sorted(), id: \.self) { direction in
                                Text("\(direction.capitalized): \(candidate.qualifyingTripsByDirection[direction] ?? 0) qualifying trips")
                                if let station = candidate.promotions[direction] {
                                    Text("Trusted for \(station) · \(direction.capitalized)")
                                } else if let date = candidate.timingDemotions[direction] {
                                    Text("Trust removed after timing conflicts · \(date.formatted())")
                                }
                            }
                            ForEach(candidate.observations.indices, id: \.self) { index in
                                let item = candidate.observations[index]
                                Text("\(item.direction.capitalized) · \(item.station ?? "Unassigned") · \(item.basis)")
                            }
                        }
                    }
                }
                PATCOBrandedSection("Built-in fingerprints by station") {
                    ForEach(BluetoothStationEvidence.westboundUnderground, id: \.self) { name in
                        DisclosureGroup("\(name) · \(report.builtInCounts[name] ?? 0)") {
                            ForEach(report.discovery.builtInReliability.indices, id: \.self) { index in
                                let row = report.discovery.builtInReliability[index]
                                if row.station == name {
                                    Text("\(row.direction.capitalized) · \(row.sha256Base64.prefix(8)): \(row.detectedTrips) of \(row.observedOpportunities) observed trips")
                                }
                            }
                        }
                    }
                }
                if !snapshot.signals.isEmpty {
                    PATCOBrandedSection("Learned signals") {
                        ForEach(snapshot.signals.indices, id: \.self) { index in
                            let signal = snapshot.signals[index]
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(signal.station) · \(signal.direction.capitalized)").font(.headline)
                                Text("\(signal.status) · \(signal.qualifyingTrips) qualifying trips")
                                if let date = signal.lastQualifyingTrip {
                                    Text("Last qualifying trip: \(date.formatted())")
                                }
                                Text(String(signal.sha256Base64.prefix(12))).font(.caption.monospaced())
                            }
                        }
                    }
                }
            } else {
                PATCOBrandedSection {
                    Text("Could not read saved fingerprints. No data was changed.")
                }
            }
        }
        .navigationTitle("Bluetooth Station Learning")
        .navigationBarTitleDisplayMode(.inline)
        .scrollContentBackground(.hidden)
        .modifier(PATCOBrandedTabSurface())
        .onAppear(perform: reload)
        .refreshable { reload() }
    }

    private func activityDetails(_ row: StationLearningLog.Row) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Active scan checks: \(row.scanChecks)")
            Text("Signals received: \(row.outcomes.values.reduce(0, +))")
            Text("Grouped by schedule only: \(row.scheduledCallbacks)")
            Text("Station detections: \(row.marks)")
            ForEach(row.outcomes.keys.sorted(), id: \.self) { reason in
                Text("\(reason): \(row.outcomes[reason, default: 0])")
            }
            ForEach(row.formats.keys.sorted(), id: \.self) { format in
                Text("\(format): \(row.formats[format, default: 0])").font(.footnote)
            }
        }
    }

    private func reload() {
            do {
                let learned = try UndergroundFingerprintLearner.exportSnapshot()
                let counts = Dictionary(grouping: BluetoothStationEvidence.candidates, by: \.station).mapValues(\.count)
                let report = Report(discovery: UndergroundDiscovery.shared.summary(), learned: learned, builtInCounts: counts,
                                    activityEnabled: DiagnosticCollection.bluetooth.enabled,
                                    activity: StationLearningLog.shared.snapshot)
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                file = FingerprintFile(data: try encoder.encode(report))
                self.report = report
                snapshot = learned
            } catch {
                snapshot = nil
                file = nil
            }
    }
}
#endif

private struct LocationDiagnosticsView: View {
    let stations: [Station]
    @ObservedObject private var tripProgress = TripProgressStore.shared
    @StateObject private var monitor = DiagnosticLocationMonitor()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @State private var visible = false
    @State private var followLocation = true
    @State private var camera: MapCameraPosition = .automatic

    var body: some View {
        GeometryReader { geometry in
        VStack(spacing: 0) {
            Map(position: $camera) {
                if let location = monitor.location {
                    if location.horizontalAccuracy >= 0 {
                        MapCircle(center: location.coordinate, radius: location.horizontalAccuracy)
                            .foregroundStyle(.blue.opacity(0.16))
                            .stroke(.blue, lineWidth: 2)
                    }
                    Annotation("Reported location", coordinate: location.coordinate) {
                        Circle()
                            .fill(.blue)
                            .frame(width: 14, height: 14)
                            .overlay(Circle().stroke(.white, lineWidth: 2))
                            .accessibilityLabel("Reported location")
                    }
                }
            }
            .overlay {
                if monitor.location == nil {
                    Text(monitor.status)
                        .padding(12)
                        .patcoBrandedPanel()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            ViewThatFits(in: .vertical) {
                readings.fixedSize(horizontal: false, vertical: true)
                ScrollView { readings }
            }
            .frame(maxHeight: geometry.size.height * 0.55)
            .layoutPriority(1)
            .patcoBrandedPanel()
            .padding(.vertical, 8)
        }
        }
        .navigationTitle("Location Diagnostics")
        .modifier(PATCOBrandedTabSurface())
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                PATCOCloseButton(label: "Close location diagnostics") { dismiss() }
            }.patcoFlatToolbar()
        }
        .onAppear {
            visible = true
            if scenePhase == .active { monitor.start() }
        }
        .onDisappear {
            visible = false
            monitor.stop()
        }
        .onChange(of: scenePhase) { _, phase in
            if visible && phase == .active { monitor.start() }
            else { monitor.stop() }
        }
        .onChange(of: monitor.location) { _, location in
            if let location, tripProgress.session?.isActive() == true {
                Task { await tripProgress.record(location, stations: stations) }
            }
            if followLocation, let location { center(on: location) }
        }
        .onChange(of: followLocation) { _, follow in
            if follow, let location = monitor.location { center(on: location) }
        }
    }

    private var readings: some View {
                VStack(alignment: .leading, spacing: 6) {
                    Text(monitor.status).font(.subheadline).foregroundStyle(.secondary)
                    if tripProgress.session?.isActive() == true, let status = tripProgress.progress.undergroundStatus {
                        LabeledContent("Trip station estimate", value: status)
                            .font(.caption)
                    }
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        LabeledContent("Nearest station") {
                            Text(LocationDiagnosticFormatting.nearbyStation(monitor.location, stations: stations, now: context.date))
                                .multilineTextAlignment(.trailing)
                        }
                    }
                    LabeledContent("Precise Location", value: monitor.preciseLocationEnabled ? "Enabled" : "Reduced accuracy")
                    if let location = monitor.location {
                        LabeledContent("Latitude", value: String(format: "%.6f", location.coordinate.latitude))
                        LabeledContent("Longitude", value: String(format: "%.6f", location.coordinate.longitude))
                        LabeledContent("Accuracy radius", value: location.horizontalAccuracy >= 0
                            ? String(format: "%.0f ft", location.horizontalAccuracy / 0.3048) : "Unavailable")
                        LabeledContent("Speed", value: LocationDiagnosticFormatting.speedInMPH(location.speed))
                        LabeledContent("Reading time", value: location.timestamp.formatted(date: .omitted, time: .standard))
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            VStack(spacing: 6) {
                                LabeledContent("Reading quality", value: readingQuality(location, now: context.date))
                                LabeledContent("Reading age", value: "\(max(0, Int(context.date.timeIntervalSince(location.timestamp)))) sec")
                            }
                        }
                    }
                    Toggle("Follow location", isOn: $followLocation)
                }
                .font(.subheadline)
                .monospacedDigit()
                .textSelection(.enabled)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
    }

    private func center(on location: CLLocation) {
        // Inspect the reported dot at street level; uncertainty remains visible in the circle and text.
        let span = 350.0
        camera = .region(MKCoordinateRegion(center: location.coordinate,
                                             latitudinalMeters: span, longitudinalMeters: span))
    }

    private func readingQuality(_ location: CLLocation, now: Date) -> String {
        guard location.horizontalAccuracy > 0 else { return "Unknown" }
        guard (0...120).contains(now.timeIntervalSince(location.timestamp)) else { return "Stale reading" }
        switch location.horizontalAccuracy {
        case ...75: return "High accuracy"
        case ...150: return "Moderate accuracy"
        case ...300: return "Low accuracy"
        default: return "Very low accuracy"
        }
    }
}

private struct DiagnosticCollectionControls: View {
    @State private var confirmClear = false
    @State private var clearing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            DiagnosticSwitch(.arrivals, "Arrival and trip activity")
            #if PATCO_BLUETOOTH_ENABLED
            if BluetoothReleaseAvailability.isEnabled {
                DiagnosticSwitch(.bluetooth, "Bluetooth station activity")
            }
            #endif
            DiagnosticSwitch(.widget, "Widget activity")
            DiagnosticSwitch(.health, "Widget refresh health")
            DiagnosticSwitch(.snapshots, "Route and schedule snapshots")
            DiagnosticSwitch(.indicator, "Widget refresh indicator")
            Text("Off by default. Turning off a log stops new entries. Existing logs stay on this device until cleared. The indicator is display only.")
                .font(.caption)
                .foregroundStyle(Color.patcoSurfaceText.opacity(0.72))
                .fixedSize(horizontal: false, vertical: true)
            Button("Clear diagnostic history", role: .destructive) { confirmClear = true }
                .disabled(clearing)
                .frame(minHeight: 44)
                .confirmationDialog("Clear saved diagnostic history?", isPresented: $confirmClear, titleVisibility: .visible) {
                    Button("Clear history", role: .destructive) {
                        #if PATCO_BLUETOOTH_ENABLED
                        StationLearningLog.shared.clear()
                        #endif
                        clearing = true
                        Task {
                            await SharedStorageExecutor.run {
                                ArrivalDiagnostics.clear()
                                SharedWidgetDiagnostics.clear()
                                WidgetRefreshHealth.clear()
                                SharedDiagnosticState.clear()
                            }
                            clearing = false
                        }
                    }
                } message: {
                    Text("Removes arrival and Bluetooth activity, widget logs, refresh history and diagnostic snapshots. Your trips and learned station signals are kept.")
                }
        }
        .font(.callout)
        .foregroundStyle(Color.patcoSurfaceText)
        .tint(Color.patcoAccent)
    }
}

private struct DiagnosticSwitch: View {
    let option: DiagnosticCollection
    let title: String
    @AppStorage private var enabled: Bool

    init(_ option: DiagnosticCollection, _ title: String) {
        self.option = option
        self.title = title
        _enabled = AppStorage(wrappedValue: false, option.key, store: DiagnosticCollection.store)
    }

    var body: some View {
        Toggle(title, isOn: $enabled)
            .frame(minHeight: 44)
            .accessibilityIdentifier(option.key)
            .onChange(of: enabled) { _, _ in
                if option == .indicator, InstalledWidgets.current.contains(.home) {
                    InstalledWidgets.reload(.home)
                }
            }
    }
}

private enum DiagnosticReportKind: String, CaseIterable, Identifiable {
    case route = "Route Decisions"
    case refresh = "Refresh Status"
    case schedule = "Schedule Data"
    var id: String { rawValue }
    var groupTitle: String {
        switch self {
        case .route: "Route Diagnostics"
        case .refresh: "Refresh Diagnostics"
        case .schedule: "Schedule Diagnostics"
        }
    }
    var symbol: String {
        switch self {
        case .route: "arrow.left.arrow.right"
        case .refresh: "arrow.clockwise"
        case .schedule: "calendar"
        }
    }
}

private struct DiagnosticReportSection {
    let title: String
    let rows: [(label: String, value: String)]
    var days: [DiagnosticReportSection] = []
    var pdfURL: URL? = nil
}

private struct DiagnosticReportView: View {
    let kind: DiagnosticReportKind
    @State private var sections: [DiagnosticReportSection] = []
    @State private var schedulePDF: BrowserURL?
    @State private var scheduleCheckDate = Date()
    @State private var isCheckingSchedules = false
    @State private var scheduleCheckStatus: String?

    private var exportText: String {
        var blocks = [kind.rawValue]
        for section in sections {
            for item in [section] + section.days {
                let lines = item.rows.map { "\($0.label): \($0.value)" }
                blocks.append(([item.title] + lines).joined(separator: "\n"))
            }
        }
        return blocks.joined(separator: "\n\n")
    }

    var body: some View {
        List {
            if kind == .schedule {
                PATCOBrandedSection("Special schedule recheck") {
                    DatePicker("Schedule date", selection: $scheduleCheckDate, displayedComponents: .date)
                        .environment(\.timeZone, PATCOClock.calendar.timeZone)
                        .disabled(isCheckingSchedules)
                    Button(action: forceScheduleCheck) {
                        HStack {
                            Label("Download and Re-parse PDFs", systemImage: "arrow.down.doc")
                            Spacer()
                            if isCheckingSchedules { ProgressView() }
                        }
                    }
                    .disabled(isCheckingSchedules)
                    .accessibilityIdentifier("diagnostics.forceSchedulePDFCheck")
                    if let scheduleCheckStatus {
                        Text(scheduleCheckStatus).font(.footnote).foregroundStyle(.secondary)
                            .accessibilityIdentifier("diagnostics.forceSchedulePDFStatus")
                    }
                }
            }
            ForEach(sections.indices, id: \.self) { index in
                let section = sections[index]
                if section.days.isEmpty {
                    PATCOBrandedSection(section.title) {
                        reportRows(section)
                    }
                } else {
                    PATCOBrandedSection {
                        DisclosureGroup(section.title) {
                            ForEach(section.days, id: \.title) { day in
                                DisclosureGroup(day.title) {
                                    if let url = day.pdfURL {
                                        Button {
                                            schedulePDF = BrowserURL(url: url)
                                        } label: {
                                            Label("View PDF", systemImage: "doc.richtext")
                                                .frame(maxWidth: .infinity, minHeight: 44)
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .tint(Color.patcoAccent)
                                        .foregroundStyle(.white)
                                    }
                                    reportRows(day)
                                }
                                .accessibilityIdentifier("diagnostics.scheduleDay.\(day.title)")
                            }
                        }
                        .tint(Color.patcoAccent)
                    }
                }
            }
        }
        .textSelection(.enabled)
        .navigationTitle(kind.rawValue)
        .sheet(item: $schedulePDF) { document in
            SafariView(url: document.url)
        }
        .scrollContentBackground(.hidden)
        .modifier(PATCOBrandedTabSurface())
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                ShareLink(item: exportText) { Image(systemName: "square.and.arrow.up") }
                    .buttonStyle(PATCOToolbarButtonStyle())
                    .accessibilityLabel("Export \(kind.rawValue.lowercased())")
            }.patcoFlatToolbar()
            ToolbarItem(placement: .topBarTrailing) {
                Button(action: reload) { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(PATCOToolbarButtonStyle())
                    .accessibilityLabel("Reload recorded diagnostics")
            }.patcoFlatToolbar()
        }
        .onAppear(perform: reload)
    }

    private func dateText(_ date: Date?) -> String {
        date?.formatted(.iso8601) ?? "Not recorded"
    }

    private func reload() {
        Task { await reloadNow() }
    }

    private func reportRows(_ section: DiagnosticReportSection) -> some View {
        ForEach(section.rows.indices, id: \.self) { index in
            let row = section.rows[index]
            VStack(alignment: .leading, spacing: 3) {
                Text(row.label).font(.subheadline.weight(.semibold))
                Text(row.value).font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @MainActor private func forceScheduleCheck() {
        guard !isCheckingSchedules else { return }
        isCheckingSchedules = true
        let date = scheduleCheckDate
        scheduleCheckStatus = "Downloading and checking the selected date and adjacent days..."
        Task { @MainActor in
            defer { isCheckingSchedules = false }
            let result = await SharedSpecialScheduleCache.refreshIfNeeded(from: date,
                calendar: PATCOClock.calendar, force: true,
                refreshInterval: SpecialScheduleRefreshPolicy.todayAppInterval)
            scheduleCheckStatus = result.failed
                ? "Check finished. Some schedules could not be verified."
                : "Download and re-parse check completed."
            await reloadNow()
        }
    }

    @MainActor private func reloadNow() async {
        let now = Date()
        let store = PATCOScheduleStore()
        let events = SharedWidgetDiagnostics.events
        func stationName(_ id: String) -> String { store.station(for: id)?.name ?? id }
        switch kind {
        case .route:
            var report: [DiagnosticReportSection] = []
            if let route = await SharedStorageExecutor.run({ SharedRouteCoordinator.current() }) {
                report.append(.init(title: "Shared route", rows: [
                    ("Route", "\(stationName(route.originId)) to \(stationName(route.destinationId))"),
                    ("Revision", String(route.revision)), ("Reason", route.reason),
                    ("Selected / changed", dateText(route.updatedAt)),
                    ("Arrival protection", route.blockedArrivalDestinationId.map {
                        "Suppressed at \(stationName($0)) until a reliable fix confirms departure"
                    } ?? "Not suppressed"),
                    ("Last station observation", dateText(route.lastLocationAt))
                ]))
            } else {
                report.append(.init(title: "Shared route", rows: [("Status", "No committed route recorded")]))
            }
            for surface in SharedDiagnosticState.Surface.allCases {
                if let snapshot = SharedDiagnosticState.snapshot(for: surface) {
                    report.append(.init(title: surface.rawValue, rows: [
                        ("Last reported route", snapshot.routeTitle),
                        ("Revision", snapshot.revision.map(String.init) ?? "Changed during preparation / unknown"),
                        ("Recorded", dateText(snapshot.recordedAt))
                    ]))
                } else {
                    report.append(.init(title: surface.rawValue, rows: [("Status", "No snapshot recorded yet")]))
                }
            }
            let decisions = events.filter { $0.title == "Route decision" || $0.title.contains("route reversed") }
            report.append(.init(title: "Recent decisions", rows: decisions.prefix(30).map {
                (dateText($0.date), $0.detail)
            }))
            if let lastArrival = ArrivalDiagnostics.events.first(where: { $0.title.hasPrefix("Arrival ") }) {
                report.append(.init(title: "Last app arrival decision", rows: [(dateText(lastArrival.date), lastArrival.detail)]))
            }
            report.append(.init(title: "Snapshot limits", rows: [("Status", "Widget routes are their last prepared routes, not confirmation of what iOS currently displays. Station names may reveal your journey.")]))
            sections = report
        case .refresh:
            var report: [DiagnosticReportSection] = [.init(title: "Refresh semantics", rows: [
                ("Requested versus completed", "Prepared means the extension built a timeline. Next requested is not a guaranteed execution or display time. Reloading this report does not refresh widgets, request location, or access the network.")
            ])]
            if let trip = await SharedTripState.currentAsync() {
                report.append(.init(title: "Shared trip state", rows: [
                    ("Route revision", String(trip.routeRevision)),
                    ("Prepared", dateText(trip.preparedAt)),
                    ("Upcoming departures", String(trip.upcoming(at: now).count)),
                    ("Shared estimate", trip.guidance?.estimateSource ?? "No usable guidance"),
                    ("Guidance expires", dateText(trip.guidance?.location.timestamp.addingTimeInterval(180))),
                    ("Last cross-widget reload requested", dateText(trip.lastBroadcastAt))
                ]))
            }
            for surface in [SharedDiagnosticState.Surface.homeScreen, .lockScreen] {
                guard let snapshot = SharedDiagnosticState.snapshot(for: surface) else {
                    report.append(.init(title: surface.rawValue, rows: [("Status", "No completed timeline recorded yet")]))
                    continue
                }
                var rows: [(String, String)] = [
                    ("Last timeline prepared", dateText(snapshot.recordedAt)),
                    ("Next refresh requested", dateText(snapshot.nextRequestedAt)),
                    ("Location reading used", dateText(snapshot.locationTimestamp)),
                    ("Travel estimate source", snapshot.travelEstimateSource ?? "Not recorded")
                ]
                if let timestamp = snapshot.locationTimestamp {
                    rows.append(("Reading age now", "\(max(0, Int(now.timeIntervalSince(timestamp)))) sec"))
                }
                if let accuracy = snapshot.accuracyMeters {
                    rows.append(("Accuracy radius", accuracy > 0 ? String(format: "%.0f ft", accuracy / 0.3048) : "Invalid"))
                }
                report.append(.init(title: surface.rawValue, rows: rows))
            }
            let attempts = events.filter { $0.title.contains("timeline") || $0.title.hasPrefix("Manual location") || $0.title == "App requested widget reload" }
            report.append(.init(title: "Recent requests and attempts", rows: attempts.prefix(20).map {
                ("\(dateText($0.date)) | \($0.title)", $0.detail)
            }))
            sections = report
        case .schedule:
            let metadata = store.feedMetadata
            var report: [DiagnosticReportSection] = [.init(title: "Schedule feed", rows: [
                ("Source", metadata == nil ? "Bundled schedule" : "Downloaded cache"),
                ("Active feed version", ScheduleVersionText.formatted(store.scheduleFeedVersion)),
                ("Bundled feed version", ScheduleVersionText.bundled),
                ("Valid through", dateText(store.scheduleFeedEndDate)),
                ("Last successful download/check", dateText(store.scheduleFeedLastCheckedAt)),
                ("Last downloaded schedule change", dateText(store.scheduleFeedLastUpdatedAt)),
                ("Expired", store.feed.map { $0.isExpired(on: now) ? "Yes" : "No" } ?? "Unknown"),
                ("Feed URL", metadata?.sourceURL.absoluteString ?? "Bundled resource"),
                ("Load error", store.loadError.map { String(describing: $0) } ?? "None")
            ])]
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .current
            let dates = (-1...1).compactMap { calendar.date(byAdding: .day, value: $0, to: now) }
            let schedules = SharedSpecialScheduleCache.schedules(matching: dates, calendar: calendar)
            do {
                let saved = try SharedSpecialScheduleCache.storage.read()
                let window = Set(dates.map { SpecialScheduleSnapshot.key($0) })
                let keys = Set(saved.days.keys).union(window).sorted().reversed()
                let formatter = DateFormatter()
                formatter.calendar = calendar
                formatter.timeZone = calendar.timeZone
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.dateFormat = "yyyyMMdd"
                var days: [DiagnosticReportSection] = []
                for key in keys {
                    let day = saved.days[key]
                    let check = day?.lastCheck
                    var rows: [(String, String)] = [
                        ("Latest attempt", dateText(day?.lastAttemptAt)),
                        ("Attempt state", day?.requestID == nil ? "No check in progress" : "Started; completion not recorded"),
                        ("Last completed result", check?.stage ?? "No detailed result recorded"),
                        ("Completed", dateText(check?.checkedAt)),
                        ("Detail", check?.detail ?? "Run a schedule check to record details."),
                        ("Last successful check", dateText(day?.lastSuccessAt)),
                        ("Previous schedule retained after this result", check?.retainedPreviousSchedule.map { $0 ? "Yes" : "No" } ?? "Not recorded")
                    ]
                    if let url = check?.sourceURL { rows.append(("Checked URL", url.absoluteString)) }
                    if let reader = check?.reader { rows.append(("Reader", reader)) }
                    if let fingerprint = check?.fingerprint { rows.append(("PDF fingerprint (SHA-256)", fingerprint)) }
                    if let page = check?.page { rows.append(("PDF page", String(page))) }
                    if let direction = check?.direction { rows.append(("Direction", direction)) }
                    if let row = check?.row { rows.append(("Timetable row", String(row))) }
                    if let station = check?.station { rows.append(("Station", station)) }
                    if let text = check?.text { rows.append(("Extracted row", text)) }
                    if window.contains(key) {
                        let cached = schedules.contains { SpecialScheduleSnapshot.key($0.serviceDate) == key }
                        rows.append(("In compatible cache", cached ? "Yes" : "No"))
                    }
                    if let schedule = day?.schedule {
                        rows.append(("Saved schedule", schedule.title))
                        rows.append(("Trips", String(schedule.trips.count)))
                        rows.append(("Schedule PDF", schedule.sourceURL.absoluteString))
                    }
                    let title = formatter.date(from: key).map {
                        $0.formatted(Date.FormatStyle(timeZone: calendar.timeZone)
                            .weekday(.abbreviated).month(.abbreviated).day().year())
                    } ?? key
                    // A failed parse can still have a PDF; a no-schedule check links to the listing.
                    let pdfURL = [check?.sourceURL, day?.schedule?.sourceURL]
                        .compactMap { $0 }
                        .first { url in
                            url.pathExtension.lowercased() == "pdf" && url.host != nil &&
                                ["https", "http"].contains(url.scheme?.lowercased() ?? "")
                        }
                    days.append(.init(title: title, rows: rows, pdfURL: pdfURL))
                }
                report.append(.init(title: "Special schedules by date", rows: [], days: days))
            } catch {
                report.append(.init(title: "Special schedule check history", rows: [("Read error", error.localizedDescription)]))
            }
            for surface in SharedDiagnosticState.Surface.allCases {
                let snapshot = SharedDiagnosticState.snapshot(for: surface)
                report.append(.init(title: "\(surface.rawValue) last reported special schedules", rows: [
                    ("Recorded", dateText(snapshot?.recordedAt)),
                    ("Applied to reported data", snapshot?.appliedSpecialSchedules.map { schedules in
                        guard !schedules.isEmpty else { return "None" }
                        // Saved reports use "title (service date)"; the title often repeats the date.
                        return schedules.map { entry in
                            guard entry.hasSuffix(")"),
                                  let separator = entry.range(of: " (", options: .backwards) else {
                                return entry
                            }
                            return String(entry[separator.upperBound...].dropLast())
                        }.joined(separator: "\n")
                    } ?? "Not recorded")
                ]))
            }
            report.append(.init(title: "Scope", rows: [("Status", "This report shows saved results. Forced checks download and re-parse PDFs for the selected date and adjacent days. A cached special schedule is not necessarily applied to the route or selected date.")]))
            sections = report
        }
    }
}

private struct WidgetRefreshHealthView: View {
    @AppStorage(WidgetRefreshHealth.indicatorKey, store: UserDefaults(suiteName: WidgetReachabilitySettings.suiteName))
    private var showIndicator = false
    typealias Run = WidgetRefreshHealth.Run
    @State private var currentBuildOnly = true
    @State private var allRuns: [Run] = []
    @State private var currentRuns: [Run] = []
    @State private var allReport = ""
    @State private var currentReport = ""
    private var records: [Run] { currentBuildOnly ? currentRuns : allRuns }
    private var report: String { currentBuildOnly ? currentReport : allReport }
    @State private var now = Date()
    @State private var expanded = false

    private func reload() {
        Task {
            let date = Date()
            let snapshot = await SharedStorageExecutor.run {
                let history = WidgetRefreshHealth.history(at: date)
                let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
                let current = history.filter { build != nil && $0.build == build }
                let schedule = SharedSpecialScheduleCache.snapshot()
                let state = schedule.verificationState(for: date, at: date)
                let verified = schedule.days[SpecialScheduleSnapshot.key(date)]?.lastSuccessAt
                    .flatMap { $0 <= date ? $0 : nil }
                return (history, Self.exportText(history, at: date, currentOnly: false, verified: verified, state: state),
                        current, Self.exportText(current, at: date, currentOnly: true, verified: verified, state: state), verified, state)
            }
            allRuns = snapshot.0
            allReport = snapshot.1
            currentRuns = snapshot.2
            currentReport = snapshot.3
            scheduleVerified = snapshot.4
            scheduleState = snapshot.5
            now = date
        }
    }

    @State private var scheduleVerified: Date?
    @State private var scheduleState = "Checking"

    private func duration(_ seconds: TimeInterval) -> String {
        if seconds < 1 { return "<1 sec" }
        return Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], maximumUnitCount: 2))
    }

    private func stamp(_ date: Date) -> String {
        date.formatted(.dateTime.month(.abbreviated).day().hour().minute().second())
    }

    var body: some View {
        let runs = records.filter { $0.activity == nil }
        let day = runs.filter { now.timeIntervalSince($0.start) <= 86400 }
        let home = day.filter(\.timeline)
        let gaps = zip(home, home.dropFirst()).map { newer, older in newer.start.timeIntervalSince(older.start) }
        let maps = day.flatMap(\.maps)
        let saved = maps.filter { $0 == "Saved" }.count
        let coverageGaps = WidgetRefreshHealth.guidanceGaps(runs, at: now)
        let coverage = WidgetRefreshHealth.Coverage(records, now: now)
        let timing = WidgetRefreshHealth.Timing(runs: records, now: now)
        List {
            PATCOBrandedSection("Home Screen widget") {
                Toggle("Current build only", isOn: $currentBuildOnly)
                Toggle("Show refresh indicator", isOn: $showIndicator)
                    .tint(Color.patcoAccent)
                    .onChange(of: showIndicator) { _, _ in
                        guard InstalledWidgets.current.contains(.home) else { return }
                        WidgetRefreshHealth.recordReload("Refresh indicator changed")
                        InstalledWidgets.reload(.home)
                    }
                Text("For about five minutes after a refresh: green means a new Maps estimate, yellow means a cached or approximate estimate, and red means no usable estimate.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            PATCOBrandedSection("Home Screen · Last 24 hours") {
                LabeledContent("Timeline runs", value: "\(home.count)")
                LabeledContent("Timelines prepared", value: "\(home.filter { $0.finished != nil }.count)")
                LabeledContent("Manual refreshes", value: "\(day.filter { $0.kind == "Manual refresh" }.count)")
                if let last = home.first {
                    LabeledContent("Last run", value: stamp(last.start))
                }
                if let longest = gaps.max() {
                    LabeledContent("Average interval", value: duration(gaps.reduce(0, +) / Double(gaps.count)))
                    LabeledContent("Longest gap", value: duration(longest))
                }
                Text("Intervals count distinct timeline runs, including those after taps. iOS doesn’t report the trigger or confirm a redraw.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            triggerSections(timing)
            timingSection(timing)
            PATCOBrandedSection("Reachability gaps · Last 24 hours") {
                if let fraction = coverage.usable {
                    LabeledContent("Estimated guidance coverage", value: fraction.formatted(.percent.precision(.fractionLength(1))))
                    LabeledContent("After recommendation expired", value: duration(coverage.expired))
                }
                if !runs.contains(where: { $0.timeline && $0.projectedGaps != nil &&
                    ($0.finished ?? .distantPast) > now.addingTimeInterval(-86400) }) && coverageGaps.isEmpty {
                    Text("Waiting for a Home Screen timeline.").foregroundStyle(.secondary)
                } else {
                    LabeledContent("Gaps", value: String(coverageGaps.count))
                    LabeledContent("Time without guidance", value: coverageGaps.isEmpty ? "0 sec" :
                        duration(coverageGaps.reduce(0) { $0 + $1.duration }))
                    if let longest = coverageGaps.map(\.duration).max() {
                        LabeledContent("Longest gap", value: duration(longest))
                        DisclosureGroup("Gap history") {
                            ForEach(coverageGaps.reversed(), id: \.start) { gap in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(duration(gap.duration)).font(.subheadline.bold())
                                    Text(stamp(gap.start) + " to " + (gap.end == now ? "now" : stamp(gap.end)))
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                Text("Estimated from prepared Home Screen timelines with departures but no reachability. Excludes disabled guidance and time at the station. Actual display times may differ.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            PATCOBrandedSection("Today’s schedule") {
                LabeledContent("Background checks · 24h", value: "\(coverage.verified) verified, \(coverage.failed) failed")
                LabeledContent("Pending / possibly interrupted", value: "\(coverage.pending) / \(coverage.interrupted)")
                LabeledContent("Superseded checks", value: String(coverage.superseded))
                LabeledContent("Schedule check", value: scheduleState)
                LabeledContent("Last verified", value: scheduleVerified.map(stamp) ?? "Not verified")
                LabeledContent("Cache age", value: scheduleVerified.map { duration(now.timeIntervalSince($0)) } ?? "Unknown")
                if scheduleVerified.map({ now.timeIntervalSince($0) >= SpecialScheduleSnapshot.widgetWarningAge }) ?? true {
                    Label("Schedule not verified in the last hour", systemImage: "exclamationmark.triangle")
                }
            }
            PATCOBrandedSection("Travel estimates · Last 24 hours") {
                LabeledContent("Fresh location fixes", value: "\(day.filter { $0.gps == "Fresh" }.count)")
                LabeledContent("Maps requests", value: "\(maps.count)")
                LabeledContent("Estimates saved", value: "\(saved)")
                LabeledContent("Maps save rate", value: maps.isEmpty ? "No requests" :
                    (Double(saved) / Double(maps.count)).formatted(.percent.precision(.fractionLength(0))))
                LabeledContent("Timelines using cached Maps", value: "\(home.filter(\.cached).count)")
                LabeledContent("Reachability unavailable", value: "\(home.filter { $0.statuses == 0 }.count)")
                Text("Location and Maps totals include manual refreshes and mode changes. A run can check both walking and driving. Only completed requests are counted.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            PATCOBrandedSection("Refresh history") {
                if runs.isEmpty {
                    Text("No refreshes recorded in the last seven days.").foregroundStyle(.secondary)
                } else {
                    DisclosureGroup("Last 7 days (\(runs.count))", isExpanded: $expanded) {
                        ForEach(runs) { run in
                            DisclosureGroup {
                                details(run, timing: timing.observations[run.id])
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(stamp(run.start)).font(.subheadline.bold())
                                    if let trigger = timing.triggers[run.id] {
                                        Text(trigger.rawValue).font(.footnote.bold())
                                        if let event = timing.evidence[run.id] {
                                            Text(activityLabel(event)).font(.footnote).foregroundStyle(.secondary)
                                        }
                                    }
                                    if let match = timing.observations[run.id] {
                                        timingLabel(match)
                                    }
                                    Text(run.kind + " · " + (run.finished == nil ? run.incompleteStatus(in: runs, at: now) :
                                        run.maps.last.map { "Maps: " + $0 } ?? run.source ?? "No estimate"))
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Widget Refresh Health")
        .navigationBarTitleDisplayMode(.inline)
        .scrollContentBackground(.hidden)
        .modifier(PATCOBrandedTabSurface())
        .onAppear(perform: reload)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                ShareLink(item: report, subject: Text("Widget Refresh Health")) {
                    Image(systemName: "square.and.arrow.up")
                }
                .buttonStyle(PATCOToolbarButtonStyle())
                .accessibilityLabel("Export Widget Refresh Health")
                .disabled(report.isEmpty)
            }.patcoFlatToolbar()
            ToolbarItem(placement: .topBarTrailing) {
                Button(action: reload) { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(PATCOToolbarButtonStyle())
                    .accessibilityLabel("Reload refresh health")
            }.patcoFlatToolbar()
        }
    }

    private func activityLabel(_ event: Run) -> String {
        let label = stamp(event.start) + " · " + event.kind + (event.source.map { ": " + $0 } ?? "")
        return label + Self.transferDetail(event)
    }

    nonisolated private static func transferDetail(_ event: Run) -> String {
        guard let id = event.transfer else { return "" }
        let days = (event.transferDates ?? []).map { SpecialScheduleSnapshot.key($0) }
        return " · Transfer \(id.uuidString.prefix(8)) · Service days: \(days.joined(separator: ", "))"
    }

    nonisolated private static func recommendationDetail(_ run: Run, stamp: (Date) -> String) -> String? {
        guard let changes = run.recommendations, let first = changes.first else { return nil }
        var text = "Recommended departure: " + (first.departure.map(stamp) ?? "None")
        for change in changes.dropFirst() {
            text += "; prepared for \(stamp(change.from)): " + (change.departure.map(stamp) ?? "None")
        }
        return text
    }

    @ViewBuilder private func triggerSections(_ timing: WidgetRefreshHealth.Timing) -> some View {
        PATCOBrandedSection("Refresh sources · Last 24 hours") {
            ForEach(WidgetRefreshHealth.Trigger.allCases, id: \.self) { trigger in
                LabeledContent(trigger.rawValue, value: String(timing.counts[trigger, default: 0]))
            }
            Text("Estimated from the preceding 30 seconds of taps and reload requests, or 10 seconds after app activation. iOS doesn’t confirm triggers.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        PATCOBrandedSection("Likely automatic refreshes") {
            if let last = timing.lastAutomaticCompletion {
                LabeledContent("Last completed", value: stamp(last))
                LabeledContent("Time since completion", value: duration(now.timeIntervalSince(last)))
            } else {
                Text("No completed automatic refresh recorded in the last 7 days.")
            }
            let intervals = timing.automaticIntervals
            let delays = timing.automaticDelays
            if let longest = intervals.max() {
                LabeledContent("Average interval · 24h", value: duration(intervals.reduce(0, +) / Double(intervals.count)))
                LabeledContent("Longest interval · 24h", value: duration(longest))
            }
            if let longest = delays.max() {
                LabeledContent("Average delay · 24h", value: duration(delays.reduce(0, +) / Double(delays.count)))
                LabeledContent("Longest delay · 24h", value: duration(longest))
                LabeledContent("Within 5 minutes · 24h", value: "\(delays.filter { $0 <= 300 }.count) of \(delays.count)")
            } else {
                Text("No comparable automatic delays in the last 24 hours.")
            }
            Text("Intervals compare automatic starts. Delays compare each start to the preceding timeline’s request, excluding early starts.")
                .font(.footnote).foregroundStyle(.secondary)
            DisclosureGroup("App and widget activity · 7 days (\(timing.activities.count))") {
                ForEach(timing.activities.reversed()) { event in
                    Text(activityLabel(event)).font(.footnote)
                }
            }
        }
    }

    nonisolated private static func exportText(_ records: [Run], at now: Date, currentOnly: Bool, verified: Date?, state: String) -> String {
        let runs = records.filter { $0.activity == nil }
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func stamp(_ date: Date) -> String { formatter.string(from: date) }
        func seconds(_ value: TimeInterval) -> String { String(format: "%.1fs", value) }
        func percent(_ count: Int, of total: Int) -> String {
            guard total > 0 else { return "No requests" }
            return (Double(count) / Double(total)).formatted(.percent.precision(.fractionLength(0)))
        }
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "unknown"
        let build = info?["CFBundleVersion"] as? String ?? "unknown"
        let day = runs.filter { now.timeIntervalSince($0.start) <= 86400 }
        let home = day.filter(\.timeline)
        let intervals = zip(home, home.dropFirst()).map { $0.start.timeIntervalSince($1.start) }
        let timing = WidgetRefreshHealth.Timing(runs: records, now: now)
        let gaps = WidgetRefreshHealth.guidanceGaps(runs, at: now)
        let maps = day.flatMap(\.maps)
        let saved = maps.filter { $0 == "Saved" }.count
        var lines = [
            "Widget Refresh Health | \(stamp(now))",
            currentOnly ? "Scope: Current build only" : "Scope: All builds, including unknown",
            "App \(version) (\(build)) | \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "Home Screen | Last 24 hours",
            "Timeline runs: \(home.count); prepared: \(home.filter { $0.finished != nil }.count)",
            "Manual refreshes: \(day.filter { $0.kind == "Manual refresh" }.count)"
        ]
        if let longest = intervals.max() {
            lines.append("Average interval: \(seconds(intervals.reduce(0, +) / Double(intervals.count))); longest: \(seconds(longest))")
        }
        lines += ["", "Estimated refresh sources | Last 24 hours",
                  "Window: 30s after taps or reload requests, 10s after app activation. iOS does not confirm triggers."]
        for trigger in WidgetRefreshHealth.Trigger.allCases {
            lines.append("\(trigger.rawValue): \(timing.counts[trigger, default: 0])")
        }
        lines.append("Last likely automatic completion: " + (timing.lastAutomaticCompletion.map {
            "\(stamp($0)) (\(seconds(now.timeIntervalSince($0))) ago)"
        } ?? "None in 7 days"))
        let intervalsAuto = timing.automaticIntervals
        let delaysAuto = timing.automaticDelays
        if let longest = intervalsAuto.max() {
            lines.append("Automatic start intervals: average \(seconds(intervalsAuto.reduce(0, +) / Double(intervalsAuto.count))); longest \(seconds(longest))")
        }
        if let longest = delaysAuto.max() {
            lines.append("Automatic delays excluding early starts: average \(seconds(delaysAuto.reduce(0, +) / Double(delaysAuto.count))); longest \(seconds(longest)); within 5 minutes: \(delaysAuto.filter { $0 <= 300 }.count) of \(delaysAuto.count)")
        }
        for mode in timing.intervalsByMode.keys.sorted() + timing.intervalsByPeriod.keys.sorted() {
            guard let samples = timing.intervalsByMode[mode] ?? timing.intervalsByPeriod[mode], !samples.isEmpty else { continue }
            let count = Double(samples.count)
            let requested = samples.reduce(0) { $0 + $1.requested } / count
            let actual = samples.reduce(0) { $0 + $1.actual } / count
            let longest = samples.map(\.actual).max() ?? 0
            lines.append("\(mode) · next likely automatic start (\(samples.count)): requested \(seconds(requested)), observed \(seconds(actual)) average; longest \(seconds(longest))")
        }
        let coverage = WidgetRefreshHealth.Coverage(records, now: now)
        if let fraction = coverage.usable {
            lines.append("Estimated guidance coverage: \(fraction.formatted(.percent.precision(.fractionLength(1)))); time after recommendation expiry: \(seconds(coverage.expired))")
        }
        lines.append("Background schedule checks by service day: \(coverage.verified) verified, \(coverage.failed) failed, \(coverage.pending) pending, \(coverage.superseded) superseded, \(coverage.interrupted) possibly interrupted")
        lines.append("App and widget activity | Last 7 days")
        for event in timing.activities.reversed() {
            var detail = "\(stamp(event.start)) | \(event.kind) | \(event.source ?? "") | Build: \(event.build ?? "unknown")"
            detail += transferDetail(event)
            if let observed = event.observed {
                detail += " | Observation to request: \(seconds(event.start.timeIntervalSince(observed)))"
                if let prepared = home.compactMap({ row -> Date? in
                    guard row.start >= event.start, row.build == event.build,
                          timing.evidence[row.id]?.id == event.id else { return nil }
                    return row.finished
                }).min() { detail += " | Observation to preparation: \(seconds(prepared.timeIntervalSince(observed)))" }
            }
            lines.append(detail)
        }
        lines += ["", "Refresh Timing | Last 24 hours",
                  "Requested: \(timing.requested); next runs observed: \(timing.observed)",
                  "Delays exclude early runs and runs following a recorded action. iOS does not confirm triggers or redraws."]
        let delays = timing.delays
        if let longest = delays.max() {
            lines.append("Average delay: \(seconds(delays.reduce(0, +) / Double(delays.count))); longest: \(seconds(longest)); within 5 minutes: \(percent(delays.filter { $0 <= 300 }.count, of: delays.count))")
        } else {
            lines.append("No comparable runs yet.")
        }
        if let target = timing.pending {
            lines.append("Next requested: \(stamp(target))" + (target < now ? " (overdue by \(seconds(now.timeIntervalSince(target))))" : ""))
        }
        lines += ["", "Reachability gaps | Last 24 hours (estimated from prepared timelines)"]
        if gaps.isEmpty && !home.contains(where: { $0.finished != nil && $0.projectedGaps != nil }) {
            lines.append("Waiting for a Home Screen timeline.")
        } else {
            lines.append("Gaps: \(gaps.count); time without guidance: \(seconds(gaps.reduce(0) { $0 + $1.duration })); longest: \(seconds(gaps.map(\.duration).max() ?? 0))")
            for gap in gaps.reversed() {
                lines.append("\(stamp(gap.start)) to \(stamp(gap.end)) | \(seconds(gap.duration))")
            }
        }
        lines += ["", "Today's schedule", "Schedule check: " + state, "Last verified: " + (verified.map(stamp) ?? "Not verified"),
                  "Cache age: " + (verified.map { seconds(now.timeIntervalSince($0)) } ?? "Unknown")]
        if verified.map({ now.timeIntervalSince($0) >= SpecialScheduleSnapshot.widgetWarningAge }) ?? true {
            lines.append("Schedule not verified in the last hour")
        }
        lines += ["", "Travel estimates | Last 24 hours",
                  "Fresh location fixes: \(day.filter { $0.gps == "Fresh" }.count)",
                  "Completed Maps requests: \(maps.count); saved: \(saved); save rate: \(percent(saved, of: maps.count))",
                  "Timelines using cached Maps: \(home.filter(\.cached).count); reachability unavailable: \(home.filter { $0.statuses == 0 }.count)",
                  "", "Refresh history | Last 7 days (\(runs.count))"]
        for run in runs {
            var fields = [stamp(run.start), run.kind, "Location: \(run.gps)",
                          "Maps: \(run.maps.isEmpty ? "No recorded result" : run.maps.joined(separator: ", "))"]
            fields.append("Build: \(run.build ?? "unknown")")
            if let trigger = timing.triggers[run.id] { fields.append(trigger.rawValue) }
            if let mode = run.travelMode { fields.append("Mode: \(mode)") }
            if let events = timing.overlaps[run.id] {
                fields.append("Other possible sources: " + events.dropFirst().map { "\($0.kind) at \(stamp($0.start))" }.joined(separator: ", "))
            }
            if let event = timing.evidence[run.id] {
                fields.append("Preceding event: \(stamp(event.start)) \(event.kind) \(event.source ?? "")")
            }
            if let stage = run.stage { fields.append("Stage: \(stage)") }
            if let summary = run.operationSummary { fields.append(summary) }
            if let reason = run.reloadReason { fields.append("Next request reason: \(reason)") }
            if let accuracy = run.accuracy { fields.append("Accuracy: \(accuracy.formatted()) m") }
            if let match = timing.observations[run.id] {
                fields += ["Requested for: \(stamp(match.target))", "Offset (negative = early): \(seconds(match.offset))",
                           "Widget action recorded: \(match.action)", "Gap before start: \(seconds(match.gap))"]
            }
            if let end = run.finished {
                fields.append("Duration: \(seconds(end.timeIntervalSince(run.start)))")
                if let time = run.estimateTime { fields.append("Estimate age: \(seconds(end.timeIntervalSince(time)))") }
            } else {
                fields.append(run.incompleteStatus(in: runs, at: now))
            }
            if let source = run.source { fields.append("Guidance: \(source)") }
            if let reason = run.stationaryReason {
                fields += ["Stationary assessment: \(reason)", "Speed: \(run.speedText)"]
            }
            if let expiry = run.displayExpiry { fields.append("Reachability expires: \(stamp(expiry))") }
            if let count = run.statuses { fields.append("Departures with guidance: \(count)") }
            if let detail = recommendationDetail(run, stamp: stamp) { fields.append(detail) }
            if let next = run.next { fields.append("Next requested: \(stamp(next))") }
            lines.append(fields.joined(separator: " | "))
        }
        return lines.joined(separator: "\n")
    }

    private func timingSection(_ timing: WidgetRefreshHealth.Timing) -> some View {
        let delays = timing.delays
        return PATCOBrandedSection("Refresh Timing · Last 24 hours") {
            LabeledContent("Refreshes requested", value: String(timing.requested))
            LabeledContent("Next runs observed", value: String(timing.observed))
            if let longest = delays.max() {
                LabeledContent("Average delay", value: duration(delays.reduce(0, +) / Double(delays.count)))
                LabeledContent("Longest delay", value: duration(longest))
                let fraction = Double(delays.filter { $0 <= 300 }.count) / Double(delays.count)
                LabeledContent("Within 5 minutes", value: fraction.formatted(.percent.precision(.fractionLength(0))))
            } else {
                Text("No comparable runs yet.").foregroundStyle(.secondary)
            }
            if let target = timing.pending {
                LabeledContent("Next requested", value: stamp(target))
                if target < now {
                    Text("No new run recorded \(duration(now.timeIntervalSince(target))) after the requested time.")
                        .font(.footnote)
                }
            }
            Text("Each request is compared with the next Home Screen run. Delay statistics exclude early runs and runs following a recorded widget action. iOS doesn’t identify the trigger.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func timingLabel(_ match: WidgetRefreshHealth.Timing.Observation) -> some View {
        let seconds = match.offset
        let color: Color = match.action || seconds < 0 ? .gray :
            (seconds <= 120 ? .green : seconds <= 300 ? .yellow : .red)
        let label = seconds < 0 ? "\(duration(-seconds)) early" :
            (seconds < 1 ? "On time" : "\(duration(seconds)) late")
        return HStack(spacing: 5) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(match.action ? "\(label) · Widget action recorded" : label)
        }.font(.footnote)
    }

    private func details(_ run: Run, timing: WidgetRefreshHealth.Timing.Observation?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Build: \(run.build ?? "unknown")")
            if let stage = run.stage { Text("Stage: \(stage)") }
            if let summary = run.operationSummary { Text(summary) }
            if let reason = run.reloadReason { Text("Next request reason: \(reason)") }
            if let accuracy = run.accuracy { Text("Accuracy: \(accuracy.formatted()) m") }
            if let timing {
                Text("Previous run: \(stamp(timing.previous))")
                Text("Requested for: \(stamp(timing.target))")
                Text("Actual start: \(stamp(timing.start))")
                if timing.gap > 0 { Text("Gap before start: \(duration(timing.gap))") }
            }
            if let end = run.finished {
                Text("Duration: \(duration(end.timeIntervalSince(run.start)))")
                Text("Location: \(run.gps)")
                Text("Maps: \(run.maps.isEmpty ? "No request" : run.maps.joined(separator: ", "))")
                if let source = run.source { Text("Guidance: \(source)") }
                if let reason = run.stationaryReason {
                    Text("Stationary assessment: \(reason)")
                    Text("Speed: \(run.speedText)")
                }
                if let expiry = run.displayExpiry { Text("Reachability expires: \(stamp(expiry))") }
                if let time = run.estimateTime {
                    Text("Estimate age at completion: \(duration(end.timeIntervalSince(time)))")
                }
                if let count = run.statuses { Text("Departures with guidance: \(count)") }
                if let detail = Self.recommendationDetail(run, stamp: stamp) { Text(detail) }
                if let next = run.next { Text("Next requested: \(stamp(next))") }
            } else {
                Text("Run in progress or interrupted.")
            }
        }.font(.footnote)
    }
}

private struct DiagnosticExport: Transferable {
    let events: [SharedWidgetDiagnostics.Event]

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .utf8PlainText) { snapshot in
            await Task.detached(priority: .userInitiated) {
                var data = Data()
                for event in snapshot.events {
                    if !data.isEmpty { data.append(10) }
                    data.append(contentsOf: event.exportLine.utf8)
                }
                return data
            }.value
        }
    }
}

private struct WidgetDiagnosticsView: View {
    @AppStorage(WidgetReachabilitySettings.enabledKey,
                store: UserDefaults(suiteName: WidgetReachabilitySettings.suiteName))
    private var widgetReachabilityEnabled = true
    var isArrivalLog = false
    private enum ActivityFilter: String, CaseIterable, Identifiable {
        case widget = "Widget"
        case app = "App"
        case all = "All"

        var id: Self { self }
    }

    @State private var events: [SharedWidgetDiagnostics.Event] = []
    @State private var activityFilter: ActivityFilter = .widget
    @State private var reloadID = UUID()
    @State private var loading = true
    @State private var rowLimit = 50

    private var visibleEvents: [SharedWidgetDiagnostics.Event] {
        if isArrivalLog { return events }
        return events.filter { event in
            switch activityFilter {
            case .widget: !event.title.hasPrefix("App ")
            case .app: event.title.hasPrefix("App ")
            case .all: true
            }
        }
    }

    var body: some View {
        List {
            PATCOBrandedSection {
                Text(isArrivalLog ? "Up to 1,700 events are stored on this device. Coordinates are recorded only while trip tracking is active. Shared exports include this location history, station names, trip times, and Bluetooth device identifiers, names and advertising data collected during tracking." : "Each widget row is one attempt. Timeline prepared means the extension built new entries, not that iOS displayed them immediately. Next requested is not a guaranteed run time.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if !isArrivalLog {
                Section {
                    Toggle("Widget reachability", isOn: $widgetReachabilityEnabled)
                        .modifier(PATCOActionRow())
                        .tint(Color.patcoAccent)
                        .onChange(of: widgetReachabilityEnabled) { _, _ in
                            DestinationRegionMonitor.shared.start()
                            if !widgetReachabilityEnabled { WidgetCommutePattern.clear() }
                            WidgetRefreshHealth.recordReload("Widget reachability changed")
                            InstalledWidgets.reload()
                        }
                } header: {
                    Text("Widget settings").foregroundStyle(.white).textCase(nil)
                } footer: {
                    Text("Use your location so widgets can show which trains you can make. May increase battery use.").foregroundStyle(.white)
                }
                Picker("Activity", selection: $activityFilter) {
                    ForEach(ActivityFilter.allCases) { filter in
                        Text(filter.rawValue).tag(filter)
                    }
                }
                .pickerStyle(.segmented)
                .modifier(PATCOActionRow())
            }

            PATCOBrandedSection("Recent activity") {
                if loading && events.isEmpty {
                    ProgressView("Loading activity…")
                } else if visibleEvents.isEmpty {
                    Text(isArrivalLog ? "No arrival activity recorded yet." : "No \(activityFilter.rawValue.lowercased()) activity recorded yet.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(visibleEvents.prefix(isArrivalLog ? rowLimit : visibleEvents.count)) { event in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(event.title)
                                .font(.subheadline.weight(.semibold))
                            Text(event.detail)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            Text(event.date.formatted(.dateTime.month(.abbreviated).day().hour().minute().second()))
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 3)
                    }
                    if isArrivalLog && rowLimit < events.count {
                        Button("Show older activity") { rowLimit += 50 }
                    }
                }
            }

            if !events.isEmpty {
                PATCOBrandedSection {
                    Button("Clear diagnostics", role: .destructive) {
                        if isArrivalLog {
                            #if PATCO_BLUETOOTH_ENABLED
                            StationLearningLog.shared.clear()
                            #endif
                            ArrivalDiagnostics.clear()
                        }
                        else {
                            SharedWidgetDiagnostics.clear()
                            WidgetRefreshHealth.clear()
                        }
                        events = []
                        rowLimit = 50
                    }
                    .disabled(loading)
                }
            }
        }
        .navigationTitle(isArrivalLog ? "Arrival Diagnostics" : "Widget Diagnostics")
        .scrollContentBackground(.hidden)
        .modifier(PATCOBrandedTabSurface())
        .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    ShareLink(item: DiagnosticExport(events: visibleEvents),
                              preview: SharePreview(isArrivalLog ? "Arrival Diagnostics" : "Widget Diagnostics")) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .disabled(loading || visibleEvents.isEmpty)
                    .buttonStyle(PATCOToolbarButtonStyle())
                    .accessibilityLabel(isArrivalLog ? "Share arrival diagnostics" : "Share widget diagnostics")
                }.patcoFlatToolbar()
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    loading = true
                    reloadID = UUID()
                } label: {
                    PATCORefreshIcon(busy: loading)
                }
                .disabled(loading)
                .buttonStyle(PATCOToolbarButtonStyle())
                .accessibilityLabel(isArrivalLog ? "Refresh arrival diagnostics" : "Refresh widget diagnostics")
            }.patcoFlatToolbar()
        }
        .task(id: reloadID) {
            loading = true
            let snapshot = await Task.detached(priority: .userInitiated) { [isArrivalLog] in
                guard isArrivalLog else { return SharedWidgetDiagnostics.events }
                let history = ArrivalDiagnostics.events
                return FranklinCoverage.reports(history) + history
            }.value
            guard !Task.isCancelled else { return }
            events = snapshot
            loading = false
        }
    }
}

private struct PrivacyPolicyView: View {
    private enum LoadState {
        case loading
        case loaded([Block])
        case failed
    }

    private enum Block: Identifiable {
        case heading(String)
        case subheading(String)
        case paragraph(String)
        case link(URL)

        var id: String {
            switch self {
            case .heading(let text): "heading-\(text)"
            case .subheading(let text): "subheading-\(text)"
            case .paragraph(let text): "paragraph-\(text)"
            case .link(let url): "link-\(url.absoluteString)"
            }
        }
    }

    @State private var loadState: LoadState = .loading

    private let rawPolicyURL = URL(
        string: "https://raw.githubusercontent.com/larryreeve/next_patco_train/main/privacy.md"
    )!
    private let githubPolicyURL = URL(
        string: "https://github.com/larryreeve/next_patco_train/blob/main/privacy.md"
    )!

    var body: some View {
        Group {
            switch loadState {
            case .loading:
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Loading privacy policy...")
                        .font(.callout)
                        .foregroundStyle(Color.patcoSurfaceText.opacity(0.66))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            case .loaded(let blocks):
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                            blockView(block)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 24)
                }

            case .failed:
                ContentUnavailableView {
                    Label("Privacy Policy Unavailable", systemImage: "wifi.exclamationmark")
                } description: {
                    Text("The policy could not be loaded from GitHub.")
                } actions: {
                    Button("Try Again") {
                        loadState = .loading
                        Task { await loadPolicy() }
                    }
                    .buttonStyle(PATCOPrimaryButtonStyle())

                    Link("View on GitHub", destination: githubPolicyURL)
                }
            }
        }
        .patcoBrandedPanel()
        .padding(.vertical, 16)
        .modifier(PATCOBrandedTabSurface())
        .navigationTitle("Privacy Policy")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .task {
            guard case .loading = loadState else { return }
            await loadPolicy()
        }
    }

    @ViewBuilder
    private func blockView(_ block: Block) -> some View {
        switch block {
        case .heading(let text):
            Text(text)
                .font(.title2.weight(.bold))
                .foregroundStyle(Color.patcoSurfaceText)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
        case .subheading(let text):
            Text(text)
                .font(.headline)
                .foregroundStyle(Color.patcoSurfaceText)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
        case .paragraph(let text):
            Text(text)
                .font(.body)
                .foregroundStyle(Color.patcoSurfaceText.opacity(0.84))
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        case .link(let url):
            Link(url.absoluteString, destination: url)
                .font(.body)
                .foregroundStyle(Color.patcoAccent)
        }
    }

    @MainActor
    private func loadPolicy() async {
        do {
            var request = URLRequest(url: rawPolicyURL)
            request.cachePolicy = .reloadRevalidatingCacheData
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse,
                  (200...299).contains(httpResponse.statusCode),
                  let markdown = String(data: data, encoding: .utf8) else {
                loadState = .failed
                return
            }
            loadState = .loaded(Self.parse(markdown))
        } catch {
            loadState = .failed
        }
    }

    private static func parse(_ markdown: String) -> [Block] {
        markdown
            .components(separatedBy: "\n\n")
            .compactMap { rawBlock -> Block? in
                let text = rawBlock.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return nil }
                let markers = text.prefix(while: { $0 == "#" }).count
                if (2...6).contains(markers), text.dropFirst(markers).first == " " {
                    return .subheading(String(text.dropFirst(markers + 1)))
                }
                if text.hasPrefix("# ") {
                    return .heading(String(text.dropFirst(2)))
                }
                if let url = URL(string: text), url.scheme == "https" {
                    return .link(url)
                }
                return .paragraph(text.replacingOccurrences(of: "\n", with: " "))
            }
    }
}

private struct OpenSourceLicenseView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 34) {
                Text("Open Source Software included in Next PATCO Train")
                    .font(.largeTitle.weight(.bold))
                    .foregroundStyle(Color.patcoSurfaceText)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 7) {
                    Text("ZIPFoundation")
                        .font(.headline.weight(.bold))

                    Text("MIT License (MIT)")
                        .font(.body)

                    Link(
                        "github.com/weichsel/ZIPFoundation",
                        destination: URL(string: "https://github.com/weichsel/ZIPFoundation")!
                    )
                    .font(.body)
                    .foregroundStyle(Color.patcoAccent)

                    Text("Copyright (c) 2017-2025 Thomas Zoechling")
                        .font(.body)
                        .padding(.top, 8)

                    Text(Self.licenseText)
                        .font(.body)
                        .foregroundStyle(Color.patcoSurfaceText.opacity(0.86))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.vertical, 28)
        }
        .patcoBrandedPanel()
        .padding(.vertical, 16)
        .modifier(PATCOBrandedTabSurface())
        .navigationTitle("Open Source Software")
        .navigationBarTitleDisplayMode(.inline)
    }

    private static let licenseText = """
    Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the \"Software\"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

    THE SOFTWARE IS PROVIDED \"AS IS\", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
    """
}

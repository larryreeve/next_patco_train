import SwiftUI
import UIKit

/// Route editing is presentation-only; the parent commits route changes.
struct HomeRouteHeader<LocationControl: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private enum StationSelection: String {
        case from, to
    }
    let savedRouteStore: SavedRouteStore
    let stations: [Station]
    let originId: Station.ID?
    let destinationId: Station.ID?
    @Binding var isRouteExpanded: Bool
    let routeSummary: String
    let routeDetailSummary: String?
    let currentStationName: String?
    let reverseRoute: () -> Void
    let selectRoute: (_ originId: Station.ID?, _ destinationId: Station.ID?, _ destinationOnly: Bool) -> Void
    @ViewBuilder var locationControl: () -> LocationControl

    private func toggleRoute() {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { isRouteExpanded.toggle() }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            let headerLayout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(spacing: 0))
            headerLayout {
                Button(action: toggleRoute) {
                    VStack(alignment: .leading, spacing: 4) {
                        if savedRouteStore.needsRouteSelection {
                            Label("Example route · Choose your stations", systemImage: "info.circle.fill")
                                .font(.subheadline.bold())
                                .foregroundStyle(Color.patcoWine)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        ViewThatFits(in: .horizontal) {
                            if !dynamicTypeSize.isAccessibilitySize {
                                Text(routeSummary).font(.title3.bold()).fixedSize()
                                Text(routeSummary).font(.headline).fixedSize()
                            }
                            Text(routeSummary).font(.headline)
                        }
                            .foregroundStyle(Color.patcoCharcoal)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        if let routeDetailSummary, !dynamicTypeSize.isAccessibilitySize {
                            Text(routeDetailSummary)
                                .patcoMenuDescription()
                                .lineLimit(dynamicTypeSize >= .xxLarge ? 2 : 1)
                                .minimumScaleFactor(0.75)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel(routeSummary)
                .accessibilityIdentifier("home.route.summary")
                .accessibilityValue(routeAccessibilityValue)
                .accessibilityHint(isRouteExpanded ? "Hide route controls" : "Change route")

                routeActions
            }
            .buttonStyle(.plain)

            if SavedRoutesFeature.isAvailable && savedRouteStore.shortcutsEnabled {
                SavedRouteShortcuts(store: savedRouteStore, stations: stations,
                                    originId: originId, destinationId: destinationId, showRouteAction: isRouteExpanded) { route in
                    selectRoute(route.originId, route.destinationId, false)
                }
            }

            if isRouteExpanded {
                VStack(alignment: .leading, spacing: 10) {
                    let layout = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 10))
                    layout {
                        stationPicker(title: "From", selection: originId, field: .from)
                        stationPicker(title: "To", selection: destinationId, field: .to)
                    }

                    if currentStationName == nil {
                        locationControl()
                    }
                }
                .padding(.top, 2)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(Color.patcoCream, in: RoundedRectangle(cornerRadius: 8))
    }

    private var routeActions: some View {
        HStack(spacing: 0) {
            if dynamicTypeSize.isAccessibilitySize {
                if let routeDetailSummary {
                    Text(routeDetailSummary)
                        .patcoMenuDescription()
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
            }
            Button {
                reverseRoute()
            } label: {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color.patcoWine)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(originId == nil || destinationId == nil || originId == destinationId)
            .accessibilityLabel("Reverse route")
            .help("Reverse route")

            Button(action: toggleRoute) {
                Image(systemName: isRouteExpanded ? "chevron.up" : "chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.patcoWine)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityHidden(true)
        }
    }



    private var routeAccessibilityValue: String {
        let state = isRouteExpanded ? "Expanded" : "Collapsed"
        return savedRouteStore.needsRouteSelection ? "Example route. Choose your stations. \(state)" : state
    }

    private func stationPicker(title: String, selection: Station.ID?, field: StationSelection) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .patcoMenuDescription()

            HStack(spacing: 6) {
                Text(stations.first(where: { $0.id == selection })?.name ?? "Select station")
                    .font(.callout.weight(.semibold))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 1 : 0.65)
                    .allowsTightening(true)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: "chevron.up.chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.patcoWine)
                    .fixedSize()
            }
            .foregroundStyle(Color.patcoCharcoal)
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 8))
            .accessibilityHidden(true)
            .overlay {
                StableStationMenu(title: title, stations: stations, selection: selection,
                                  identifier: "home.route.\(field.rawValue)") { stationID in
                    if field == .from {
                        selectRoute(stationID, destinationId, false)
                    } else {
                        selectRoute(originId, stationID, true)
                    }
                }
            }
        }
    }

}

/// Retain the native menu across home countdown, location and schedule updates.
private struct StableStationMenu: UIViewRepresentable {
    let title: String
    let stations: [Station]
    let selection: Station.ID?
    let identifier: String
    let onSelect: (Station.ID) -> Void

    struct Item: Equatable {
        let id: Station.ID
        let name: String
    }

    final class Coordinator {
        fileprivate var items: [Item] = []
        var selection: Station.ID?
        var onSelect: (Station.ID) -> Void

        init(onSelect: @escaping (Station.ID) -> Void) {
            self.onSelect = onSelect
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onSelect: onSelect) }

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .custom)
        button.showsMenuAsPrimaryAction = true
        button.accessibilityHint = "Choose a station"
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        let coordinator = context.coordinator
        // Refresh the callback even when the menu stays unchanged, so selecting
        // one endpoint uses the latest value of the other endpoint.
        coordinator.onSelect = onSelect
        button.accessibilityIdentifier = identifier
        button.accessibilityLabel = "\(title), \(stations.first { $0.id == selection }?.name ?? "Select station")"
        let items = stations.map { Item(id: $0.id, name: $0.name) }
        guard button.menu == nil || coordinator.items != items || coordinator.selection != selection else { return }
        coordinator.items = items
        coordinator.selection = selection
        button.menu = UIMenu(options: .singleSelection, children: items.map { item in
            UIAction(title: item.name, identifier: UIAction.Identifier(item.id),
                     state: item.id == selection ? .on : .off) { [weak coordinator] _ in
                coordinator?.onSelect(item.id)
            }
        })
    }
}

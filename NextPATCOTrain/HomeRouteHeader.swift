import SwiftUI
import UIKit

/// Route editing is presentation-only; the parent commits route changes.
struct HomeRouteHeader<LocationControl: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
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
    let showLastTrain: () -> Void
    let reverseRoute: () -> Void
    let selectRoute: (_ originId: Station.ID?, _ destinationId: Station.ID?, _ destinationOnly: Bool) -> Void
    @ViewBuilder var locationControl: () -> LocationControl

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
            Button {
                withAnimation(.snappy) {
                    isRouteExpanded.toggle()
                }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(routeSummary)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if let routeDetailSummary {
                        Text(routeDetailSummary)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.74))
                            .lineLimit(dynamicTypeSize >= .xxLarge ? 2 : 1)
                            .minimumScaleFactor(0.75)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(routeSummary)
            .accessibilityIdentifier("home.route.summary")
            .accessibilityValue(isRouteExpanded ? "Expanded" : "Collapsed")
            .accessibilityHint(isRouteExpanded ? "Hide route controls" : "Change route")

            }

            let controlsLayout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 8))
                : AnyLayout(HStackLayout(alignment: .center, spacing: 4))
            controlsLayout {
                if SavedRoutesFeature.isAvailable && savedRouteStore.shortcutsEnabled {
                    SavedRouteShortcuts(store: savedRouteStore, stations: stations,
                                        originId: originId, destinationId: destinationId,
                                        showLastTrain: showLastTrain) { route in
                        selectRoute(route.originId, route.destinationId, false)
                    }
                } else {
                    Spacer(minLength: 0)
                    Menu {
                        Button("Last train tonight", systemImage: "moon.stars", action: showLastTrain)
                            .disabled(originId == nil || destinationId == nil || originId == destinationId)
                            .accessibilityIdentifier("home.lastTrain")
                    } label: {
                        Image(systemName: "ellipsis").frame(width: 44, height: 44)
                            .foregroundStyle(.white)
                    }
                    .accessibilityLabel("Route options")
                    .accessibilityIdentifier("home.route.options")
                }

                HStack(spacing: 4) {
                Button {
                    reverseRoute()
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(originId == nil || destinationId == nil || originId == destinationId)
                .accessibilityLabel("Reverse route")
                .help("Reverse route")

                Button {
                    withAnimation(.snappy) {
                        isRouteExpanded.toggle()
                    }
                } label: {
                    Image(systemName: isRouteExpanded ? "checkmark" : "pencil")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isRouteExpanded ? "Hide route controls" : "Change route")
                .accessibilityIdentifier("home.route.edit")
                .help(isRouteExpanded ? "Done editing route" : "Change route")
                }
                .fixedSize(horizontal: true, vertical: false)
            }

            if isRouteExpanded {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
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
        .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.white.opacity(0.18), lineWidth: 1)
        )
    }



    private func stationPicker(title: String, selection: Station.ID?, field: StationSelection) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.62))

            HStack(spacing: 6) {
                Text(stations.first(where: { $0.id == selection })?.name ?? "Select station")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.68)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white.opacity(0.58))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
            .background(Color.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 8))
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

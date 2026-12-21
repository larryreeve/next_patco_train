import SwiftUI

struct TripFareSummary: View {
    let departure: Departure
    let onOpenStationInformation: (StationInformationDestination) -> Void
    private var fare: PATCOFare { PATCOFare(origin: departure.origin, destination: departure.destination) }

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 8) {
                Text("\(fare.oneWayText) one way · \(fare.roundTripText) round trip")
                Label("Bikes \(departure.trip.bikesAllowed ? "allowed" : "not allowed")", systemImage: "bicycle")
                Divider().padding(.vertical, 4)
                Text(
                    "Elevator status isn't verified in the app. Check PATCO before traveling."
                )
                    .patcoMenuDescription()
                stationAccessibility(departure.origin, role: "Departure")
                stationAccessibility(departure.destination, role: "Destination")
                Link(destination: URL(string: "https://www.ridepatco.org/status/")!) {
                    Label("Check PATCO elevator status", systemImage: "arrow.up.right.square")
                        .patcoMenuTitle()
                        .frame(minHeight: 54, alignment: .leading)
                }
                .foregroundStyle(Color.patcoWine)
            }
            .font(.callout)
            .foregroundStyle(Color.patcoCharcoal)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Text("Fares & accessibility")
        }
        .disclosureGroupStyle(PATCODisclosureStyle())
        .accessibilityIdentifier("trip.fares")
    }

    private func stationAccessibility(_ station: Station, role: String) -> some View {
        Group {
            if let url = URL(string: station.url),
                ["https", "http"].contains(url.scheme?.lowercased() ?? "")
            {
                Button {
                    onOpenStationInformation(StationInformationDestination(station: station, url: url))
                } label: {
                    stationInformationRow(station, role: role, canOpen: true)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.patcoWine)
                .accessibilityLabel("Station information for \(role.lowercased()), \(station.name)")
                .accessibilityHint("Opens station information")
            } else {
                stationInformationRow(station, role: role, canOpen: false)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func stationInformationRow(_ station: Station, role: String, canOpen: Bool) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(role)
                    .patcoMenuDescription()
                Text(station.name)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(canOpen ? Color.patcoWine : Color.patcoCharcoal)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if canOpen {
                PATCOMenuIndicator(symbol: "chevron.right")
            }
        }
        .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}

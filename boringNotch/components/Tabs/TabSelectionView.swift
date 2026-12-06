//
//  TabSelectionView.swift
//  boringNotch
//
//  Created by Hugo Persson on 2024-08-25.
//

import Defaults
import SwiftUI

struct TabModel: Identifiable {
    let id = UUID()
    let label: String
    let icon: String
    let view: NotchViews
}

let tabs = [
    TabModel(label: "Home", icon: "house.fill", view: .home),
    TabModel(label: "Shelf", icon: "tray.fill", view: .shelf)
]

/// AI Control Center tab, appended only when the feature is enabled.
let aiTab = TabModel(label: "AI", icon: "gauge.with.needle.fill", view: .ai)

struct TabSelectionView: View {
    @ObservedObject var coordinator = BoringViewCoordinator.shared
    @Namespace var animation
    @Default(.boringShelf) private var shelfEnabled
    @Default(.aiControlCenterEnabled) private var aiEnabled

    private var visibleTabs: [TabModel] {
        // Original behaviour: Home + Shelf when the shelf is enabled. AI is added on top.
        // Upstream can still open the Shelf page with the shelf disabled (close() picks .shelf when
        // items exist); keep its tab visible then so the shown page always has a selected tab.
        let showShelf = shelfEnabled || coordinator.currentView == .shelf
        var result = showShelf ? tabs : tabs.filter { $0.view != .shelf }
        if aiEnabled { result.append(aiTab) }
        return result
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(visibleTabs) { tab in
                    TabButton(label: tab.label, icon: tab.icon, selected: coordinator.currentView == tab.view) {
                        withAnimation(.smooth) {
                            coordinator.currentView = tab.view
                        }
                    }
                    .frame(height: 26)
                    .foregroundStyle(tab.view == coordinator.currentView ? .white : .gray)
                    .background {
                        if tab.view == coordinator.currentView {
                            Capsule()
                                .fill(coordinator.currentView == tab.view ? Color(nsColor: .secondarySystemFill) : Color.clear)
                                .matchedGeometryEffect(id: "capsule", in: animation)
                        } else {
                            Capsule()
                                .fill(coordinator.currentView == tab.view ? Color(nsColor: .secondarySystemFill) : Color.clear)
                                .matchedGeometryEffect(id: "capsule", in: animation)
                                .hidden()
                        }
                    }
            }
        }
        .clipShape(Capsule())
    }
}

#Preview {
    BoringHeader().environmentObject(BoringViewModel())
}

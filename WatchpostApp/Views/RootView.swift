import SwiftUI
import UIKit

/// Event playback pushes onto a stack on compact screens and opens in the detail column on iPad.
struct RootView: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var model: AppModel
    @State private var path: [RecordedEvent] = []
    @State private var splitVisibility: NavigationSplitViewVisibility = .automatic
    @State private var savedSplitVisibility: NavigationSplitViewVisibility?

    /// The app makes its own model. A test hands in one that is already set up.
    init(model: AppModel = AppModel()) {
        _model = State(initialValue: model)
    }

    var body: some View {
        Group {
            if UIDevice.current.userInterfaceIdiom == .pad, horizontalSizeClass == .regular, model.mode != .connect {
                NavigationSplitView(columnVisibility: $splitVisibility) {
                    EventsScreen { path = [$0] }
                        .navigationSplitViewColumnWidth(min: 260, ideal: 310, max: 385)
                } detail: {
                    NavigationStack {
                        if let event = path.last {
                            PlaybackScreen(event: event, onFullscreenChange: showFullscreen).id(event.id)
                        } else {
                            ContentUnavailableView("Select an event", systemImage: "video")
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(Color.canvas)
                        }
                    }
                }
                .navigationSplitViewStyle(.balanced)
            } else {
                NavigationStack(path: $path) {
                    root.navigationDestination(for: RecordedEvent.self) { event in PlaybackScreen(event: event) }
                }
            }
        }
        .environment(model)
        .tint(.action)
        .task { model.restore() }
        .onChange(of: model.mode) { old, new in
            // Another place entirely: nothing of the old stack is still true.
            if old != new { path.removeAll() }
        }
        .sheet(isPresented: Binding(
            get: { model.sessionExpired },
            set: { if !$0 { model.dismissSessionNotice() } }
        )) {
            // A sheet is shown with what surrounds the view this modifier sits on, and this
            // one sits outside `.environment(model)` and `.tint(.action)` above. Sheets
            // opened from a screen inside the stack get both from there; this page is
            // handed them. Without the model the page ended the app the moment it
            // appeared, on every launch, in builds 1 to 4.
            ReconnectSheet()
                .environment(model)
                .tint(.action)
        }
    }

    private func showFullscreen(_ fullscreen: Bool) {
        if fullscreen, savedSplitVisibility == nil {
            savedSplitVisibility = splitVisibility
            splitVisibility = .detailOnly
        } else if !fullscreen, let savedSplitVisibility {
            splitVisibility = savedSplitVisibility
            self.savedSplitVisibility = nil
        }
    }

    @ViewBuilder
    private var root: some View {
        switch model.mode {
        case .connect:
            ConnectScreen()
        case .demo, .server:
            EventsScreen()
        }
    }
}

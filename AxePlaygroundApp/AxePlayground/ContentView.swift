//
//  ContentView.swift
//  AxePlayground
//
//  Created by Cameron on 23/05/2025.
//

import SwiftUI

struct ContentView: View {
    @StateObject private var navigationManager = NavigationManager.shared
    @State private var navigationPath = NavigationPath()
    @State private var showSwipeTestModal = false
    @State private var showMediaPattern = false
    
    var body: some View {
        NavigationStack(path: $navigationPath) {
            MainMenuView(showSwipeTestModal: $showSwipeTestModal, showMediaPattern: $showMediaPattern)
                .navigationDestination(for: String.self) { screen in
                    destinationView(for: screen)
                }
        }
        .fullScreenCover(isPresented: $showSwipeTestModal) {
            SwipeTestView()
        }
        .fullScreenCover(isPresented: $showMediaPattern) {
            MediaPatternView { showMediaPattern = false }
        }
        .onAppear {
            openDirectScreen(navigationManager.directLaunchScreen)
        }
        .onChange(of: navigationManager.directLaunchScreen) { _, screen in
            openDirectScreen(screen)
        }
    }

    private func openDirectScreen(_ screen: String?) {
        guard let screen else { return }
        switch screen {
        case "swipe-test":
            showSwipeTestModal = true
        case "media-pattern":
            showMediaPattern = true
        default:
            navigationPath.append(screen)
        }
    }

    @ViewBuilder
    private func destinationView(for screen: String) -> some View {
        switch DemoMode.allows(screen) ? screen : "" {
        // Touch & Gestures
        case "tap-test":
            TapTestView()
        case "touch-control":
            TouchControlView()
        case "touch-monitor":
            TouchMonitorView()
                .navigationTitle("Touch Monitor")
                .navigationBarTitleDisplayMode(.inline)
        case "agent-examples":
            AgentExamplesView()
                .navigationTitle("Agent Examples")
                .navigationBarTitleDisplayMode(.inline)
        case "controls", "duo-controls":
            ControlsView()
                .navigationTitle("Controls")
                .navigationBarTitleDisplayMode(.inline)
        case "hinge-layout":
            HingeLayoutView()
                .navigationTitle("Hinge Layout")
                .navigationBarTitleDisplayMode(.inline)
        case "inset-window":
            InsetWindowView()
                .navigationTitle("Smaller Window")
                .navigationBarTitleDisplayMode(.inline)
        case "drawing":
            DrawingView()
                .navigationTitle("Drawing")
                .navigationBarTitleDisplayMode(.inline)
        case "zoom":
            ZoomView()
                .navigationTitle("Zoom")
                .navigationBarTitleDisplayMode(.inline)
        case "sketch":
            SketchView()
                .navigationTitle("Sketch")
                .navigationBarTitleDisplayMode(.inline)
        case "gesture-presets":
            GesturePresetsView()
        case "landscape-coordinate-test":
            LandscapeCoordinateTestView()
        case "switch-test":
            SwitchTestView()
        case "tab-view-test":
            TabViewTestView()
        case "slider-value-test":
            SliderValueTestView()
        case "searchable-test":
            SearchableTestView()
        case "toolbar-picker-test":
            ToolbarPickerTestView()
        case "alert-test":
            AlertTestView()
        case "sheet-test":
            SheetTestView()
        case "context-menu-test":
            ContextMenuTestView()
        case "modal-navigation-test":
            ModalNavigationTestView()
        case "long-scroll-test":
            LongScrollTestView()
            
        // Input & Text
        case "text-input":
            TextInputView()
        case "key-press":
            KeyPressView()
        case "key-sequence":
            KeySequenceView()
        case "web-sign-in":
            WebSignInView()

        // Hardware
        case "button-test":
            ButtonTestView()
        case "batch-test":
            BatchTestView()
        case "batch-login-flow":
            BatchLoginFlowView()

        default:
            Text("Screen not found")
        }
    }
}

struct MainMenuView: View {
    @Binding var showSwipeTestModal: Bool
    @Binding var showMediaPattern: Bool
    
    /// The menu, without the screens a demo's visitor may not open and the sections that leaves empty.
    private var shownSections: [(String, [(String, String, String)])] {
        menuSections.map { ($0.0, $0.1.filter { DemoMode.allows($0.0) }) }.filter { !$0.1.isEmpty }
    }

    private let menuSections: [(String, [(String, String, String)])] = [
        ("Touch & Gestures", [
            ("tap-test", "Tap Test", "Displays coordinates of CLI taps"),
            ("touch-control", "Touch Control", "Touch down/up events"),
            ("touch-monitor", "Touch Monitor", "Records one or two real touch contacts"),
            ("controls", "Controls", "Every basic control, with a record of the input it receives"),
            ("agent-examples", "Agent Examples", "Duplicate targets, nested lists and system permission UI"),
            ("hinge-layout", "Hinge Layout", "Document and controls follow the real fold region"),
            ("media-pattern", "Capture Markers", "Upright colour markers for captures and movies"),
            ("inset-window", "Smaller Window", "Controls in a real window with a screen offset"),
            ("swipe-test", "Swipe Test", "Shows CLI swipe paths"),
            ("gesture-presets", "Gesture Presets", "Spin, pinch and twist a cube with real fingers"),
            ("drawing", "Drawing", "Draws every finger; records the first as a screen-space path"),
            ("zoom", "Zoom", "Pinch to zoom a scroll view in and out"),
            ("sketch", "Sketch", "PencilKit canvas with the system tool picker"),
            ("landscape-coordinate-test", "Landscape Coordinates", "Verifies orientation-aware taps"),
            ("switch-test", "Switch Test", "SwiftUI and UIKit switch controls"),
            ("tab-view-test", "TabView Test", "Standard SwiftUI tab switching")
        ]),
        ("Input & Text", [
            ("text-input", "Text Input", "Text typed by CLI commands"),
            ("key-press", "Key Press", "Detects CLI key events"),
            ("key-sequence", "Key Sequence", "Detects CLI key sequences"),
            ("web-sign-in", "Web Sign In", "Sign-in page in a web view")
        ]),
        ("Hardware", [
            ("button-test", "Button Test", "Hardware button press detection")
        ]),
        ("Batch", [
            ("batch-test", "Batch Test", "State changes + delayed element appearance"),
            ("batch-login-flow", "Batch Login Flow", "Multi-step login + loading + post-login action")
        ]),
        ("Accessibility", [
            ("slider-value-test", "Slider Value Test", "Numeric AXValue with selector tap"),
            ("searchable-test", "Searchable Test", "Navigation search field targeting"),
            ("toolbar-picker-test", "Toolbar Picker Test", "Toolbar segmented picker targeting")
        ]),
        ("Presentation", [
            ("alert-test", "Alert Test", "Alert presentation and button targeting"),
            ("sheet-test", "Sheet Test", "Sheet presentation and actions"),
            ("context-menu-test", "Context Menu Test", "Long press menu targeting"),
            ("modal-navigation-test", "Modal Navigation Test", "Modal route and nested navigation refresh"),
            ("long-scroll-test", "Long Scroll Test", "Dedicated long scroll coverage")
        ])
    ]
    
    var body: some View {
        List {            
            ForEach(shownSections, id: \.0) { section in
                Section(section.0) {
                    ForEach(section.1, id: \.0) { item in
                        if item.0 == "swipe-test" || item.0 == "media-pattern" {
                            Button {
                                if item.0 == "media-pattern" {
                                    showMediaPattern = true
                                } else {
                                    showSwipeTestModal = true
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.1)
                                        .font(.headline)
                                    Text(item.2)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                .foregroundColor(.primary)
                            }
                        } else {
                            NavigationLink(value: item.0) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.1)
                                        .font(.headline)
                                    Text(item.2)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            

        }
        .navigationTitle("AXe Playground")
        .navigationBarTitleDisplayMode(.large)
    }
}

struct BatchTestView: View {
    @State private var currentState = "Initial"
    @State private var showStateTarget = false
    @State private var showDelayedTarget = false

    var body: some View {
        VStack(spacing: 16) {
            Text("Batch Playground")
                .font(.title2)
                .fontWeight(.bold)
                .accessibilityIdentifier("batch-test-title")

            Text("Current State: \(currentState)")
                .font(.headline)
                .accessibilityIdentifier("batch-current-state")
                .accessibilityValue(currentState)

            Button("Trigger State Change") {
                currentState = "State changed"
                showStateTarget = true
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("batch-state-change-trigger")

            if showStateTarget {
                Button("State Target") {
                    currentState = "State target tapped"
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("batch-state-target")
            }

            Button("Trigger Delayed Element") {
                currentState = "Waiting for delayed target"
                showDelayedTarget = false
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    showDelayedTarget = true
                    currentState = "Delayed target visible"
                }
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("batch-delayed-trigger")

            if showDelayedTarget {
                Button("Delayed Target") {
                    currentState = "Delayed target tapped"
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("batch-delayed-target")
            }

            Spacer()
        }
        .padding()
        .navigationTitle("Batch Test")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("batch-test-screen")
    }
}

struct BatchLoginFlowView: View {
    private enum Stage {
        case email
        case password
        case loading
        case dashboard
        case settings

        var title: String {
            switch self {
            case .email: return "Email"
            case .password: return "Password"
            case .loading: return "Loading"
            case .dashboard: return "Dashboard"
            case .settings: return "Settings"
            }
        }
    }

    @State private var stage: Stage = .email
    @State private var email = ""
    @State private var password = ""
    @FocusState private var focusedField: Field?

    private enum Field {
        case email
        case password
    }

    var body: some View {
        VStack(spacing: 16) {
            Text("Fake Login Flow")
                .font(.title2)
                .fontWeight(.bold)
                .accessibilityIdentifier("batch-login-title")

            Text("Current Screen: \(stage.title)")
                .font(.headline)
                .accessibilityIdentifier("batch-login-current-screen")
                .accessibilityValue(stage.title)

            switch stage {
            case .email:
                TextField("Email", text: $email)
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.emailAddress)
                    .focused($focusedField, equals: .email)
                    .accessibilityIdentifier("batch-login-email-field")
                    .accessibilityValue(email.isEmpty ? "empty" : email)

                Button("Continue") {
                    stage = .password
                    focusedField = .password
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("batch-login-continue")

            case .password:
                SecureField("Password", text: $password)
                    .textFieldStyle(.roundedBorder)
                    .focused($focusedField, equals: .password)
                    .accessibilityIdentifier("batch-login-password-field")
                    .accessibilityValue(password.isEmpty ? "empty" : "entered")

                Button("Sign In") {
                    stage = .loading
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 2_500_000_000)
                        stage = .dashboard
                    }
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("batch-login-sign-in")

            case .loading:
                ProgressView("Signing in…")
                    .accessibilityIdentifier("batch-login-loading-indicator")
                Text("Please wait")
                    .foregroundColor(.secondary)

            case .dashboard:
                Text("Welcome, \(email.isEmpty ? "User" : email)")
                    .accessibilityIdentifier("batch-login-welcome")
                Button("Open Settings") {
                    stage = .settings
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("batch-login-open-settings")

            case .settings:
                Text("Settings Opened")
                    .font(.headline)
                    .accessibilityIdentifier("batch-login-settings-opened")
                Button("Toggle Preference") {}
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("batch-login-toggle-preference")
            }

            Spacer()
        }
        .padding()
        .navigationTitle("Batch Login")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("batch-login-screen")
        .onAppear {
            focusedField = .email
        }
    }
}

#Preview {
    ContentView()
}

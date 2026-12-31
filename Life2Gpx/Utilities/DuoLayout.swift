import SwiftUI
import UIKit

// MARK: - Duo Layout Metrics

/// Pure geometry description of a system division region (such as the iPhone Duo hinge).
struct DuoDivisionRect: Equatable, Sendable {
    let frame: CGRect
    let isActive: Bool
}

/// Resolved adaptive layout state for iPhone Duo (inner/outer displays, book/tabletop postures)
/// and regular-width displays (such as iPad).
struct DuoLayoutMetrics: Equatable, Sendable {
    static let compact = DuoLayoutMetrics(
        isSideBySide: false,
        containerSize: .zero,
        leftPaneWidth: 0,
        dividerWidth: 0,
        rightPaneWidth: 0,
        hasActiveVerticalHinge: false,
        horizontalDivisionY: nil,
        horizontalDivisionHeight: 0,
        safeAreaInsets: EdgeInsets()
    )

    /// True when the screen should display Map on the left pane and Timeline/Cards on the right pane.
    let isSideBySide: Bool
    /// Full keyboard-invariant container size in points.
    let containerSize: CGSize
    /// Width of the left (map) pane in side-by-side mode, or full width in compact mode.
    let leftPaneWidth: CGFloat
    /// Width of the center divider / vertical hinge gap in side-by-side mode.
    let dividerWidth: CGFloat
    /// Width of the right (timeline/cards) pane in side-by-side mode, or full width in compact mode.
    let rightPaneWidth: CGFloat
    /// True when an active vertical hinge (e.g. partially folded book pose on iPhone Duo) is present.
    let hasActiveVerticalHinge: Bool
    /// Non-nil when a horizontal division region (e.g. rotated portrait / tabletop pose on iPhone Duo) is present.
    let horizontalDivisionY: CGFloat?
    /// Height of the horizontal division gap when present.
    let horizontalDivisionHeight: CGFloat
    /// Safe area insets of the workspace container.
    let safeAreaInsets: EdgeInsets

    /// Resolves whether to use side-by-side Duo layout (left map, right timeline & cards)
    /// or stacked compact layout, honoring physical iPhone Duo division/hinge geometry when available.
    static func resolve(
        containerSize: CGSize,
        horizontalSizeClass: UserInterfaceSizeClass?,
        verticalSizeClass: UserInterfaceSizeClass?,
        safeAreaInsets: EdgeInsets = EdgeInsets(),
        divisionRects: [DuoDivisionRect] = []
    ) -> DuoLayoutMetrics {
        guard containerSize.width > 0, containerSize.height > 0 else {
            return DuoLayoutMetrics(
                isSideBySide: false,
                containerSize: containerSize,
                leftPaneWidth: max(0, containerSize.width),
                dividerWidth: 0,
                rightPaneWidth: max(0, containerSize.width),
                hasActiveVerticalHinge: false,
                horizontalDivisionY: nil,
                horizontalDivisionHeight: 0,
                safeAreaInsets: safeAreaInsets
            )
        }

        // 1. Check for a vertical physical division region (iPhone Duo unfolded in book/open orientation).
        // Note: UIViewReservedRegion.frame includes interactive margins (~16pt per side) even when flat.
        // Align the split cleanly at the hinge centerline with a crisp 1pt divider instead of leaving a wide blank gap.
        if let verticalRegion = divisionRects.first(where: { region in
            region.frame.height >= region.frame.width &&
            region.frame.midX > containerSize.width * 0.25 &&
            region.frame.midX < containerSize.width * 0.75
        }) {
            let fullWidth = containerSize.width + safeAreaInsets.leading + safeAreaInsets.trailing
            let fullHeight = containerSize.height + safeAreaInsets.top + safeAreaInsets.bottom
            if fullWidth >= 600 && fullHeight >= 480 {
                let dividerWidth: CGFloat = 1
                let leftWidth = max(0, min(containerSize.width - dividerWidth, floor(verticalRegion.frame.midX - 0.5)))
                let rightWidth = max(0, containerSize.width - leftWidth - dividerWidth)
                return DuoLayoutMetrics(
                    isSideBySide: true,
                    containerSize: containerSize,
                    leftPaneWidth: leftWidth,
                    dividerWidth: dividerWidth,
                    rightPaneWidth: rightWidth,
                    hasActiveVerticalHinge: verticalRegion.isActive,
                    horizontalDivisionY: nil,
                    horizontalDivisionHeight: 0,
                    safeAreaInsets: safeAreaInsets
                )
            }
        }

        // 2. Check for a horizontal physical division region (iPhone Duo rotated portrait / tabletop pose).
        if let horizontalRegion = divisionRects.first(where: { region in
            region.frame.width > region.frame.height &&
            region.frame.midY > containerSize.height * 0.25 &&
            region.frame.midY < containerSize.height * 0.75
        }) {
            return DuoLayoutMetrics(
                isSideBySide: false,
                containerSize: containerSize,
                leftPaneWidth: containerSize.width,
                dividerWidth: 0,
                rightPaneWidth: containerSize.width,
                hasActiveVerticalHinge: false,
                horizontalDivisionY: max(0, horizontalRegion.frame.minY),
                horizontalDivisionHeight: max(0, horizontalRegion.frame.height),
                safeAreaInsets: safeAreaInsets
            )
        }

        // 3. Fallback based on size classes + full physical canvas dimensions (including asymmetric safe area
        // insets such as iPhone Duo's trailing vertical status bar) so the split lands on the exact center hinge.
        let fullWidth = containerSize.width + safeAreaInsets.leading + safeAreaInsets.trailing
        let fullHeight = containerSize.height + safeAreaInsets.top + safeAreaInsets.bottom
        let isWideRegularCanvas =
            horizontalSizeClass == .regular &&
            (verticalSizeClass == .regular || fullHeight >= 540) &&
            fullWidth >= 700

        if isWideRegularCanvas {
            let dividerWidth: CGFloat = 1
            let physicalCenterInContainer = fullWidth * 0.5 - safeAreaInsets.leading
            let leftWidth = max(0, min(containerSize.width - dividerWidth, floor(physicalCenterInContainer - 0.5)))
            let rightWidth = max(0, containerSize.width - leftWidth - dividerWidth)
            return DuoLayoutMetrics(
                isSideBySide: true,
                containerSize: containerSize,
                leftPaneWidth: leftWidth,
                dividerWidth: dividerWidth,
                rightPaneWidth: rightWidth,
                hasActiveVerticalHinge: false,
                horizontalDivisionY: nil,
                horizontalDivisionHeight: 0,
                safeAreaInsets: safeAreaInsets
            )
        }

        return DuoLayoutMetrics(
            isSideBySide: false,
            containerSize: containerSize,
            leftPaneWidth: containerSize.width,
            dividerWidth: 0,
            rightPaneWidth: containerSize.width,
            hasActiveVerticalHinge: false,
            horizontalDivisionY: nil,
            horizontalDivisionHeight: 0,
            safeAreaInsets: safeAreaInsets
        )
    }

    static func divisionRects(from proxy: GeometryProxy) -> [DuoDivisionRect] {
        if #available(iOS 27.1, *) {
            return proxy
                .reservedRegions(kind: .division, options: .includeInactive)
                .map { DuoDivisionRect(frame: $0.frame, isActive: $0.isActive) }
        }
        return []
    }
}

// MARK: - Display Helpers (avoid deprecated UIScreen.main on multi-display devices)

@MainActor
enum ActiveDisplayMetrics {
    static var currentWindowScene: UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first(where: { $0.activationState == .foregroundActive })
            ?? scenes.first(where: { $0.activationState == .foregroundInactive })
            ?? scenes.first
    }

    static var screenScale: CGFloat {
        currentWindowScene?.screen.scale ?? 3.0
    }

    static var screenBounds: CGRect {
        currentWindowScene?.coordinateSpace.bounds ?? CGRect(x: 0, y: 0, width: 390, height: 844)
    }
}

// MARK: - Environment Keys

private struct DuoLayoutMetricsKey: EnvironmentKey {
    static let defaultValue: DuoLayoutMetrics = .compact
}

private struct DuoDismissActionKey: EnvironmentKey {
    static let defaultValue: (() -> Void)? = nil
}

private struct DuoPresentationCoordinatorKey: EnvironmentKey {
    static let defaultValue: DuoPresentationCoordinator? = nil
}

private struct DuoBaseRightPaneOccludedKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

private struct DuoBaseRightPaneOpaqueCoveredKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

private struct DuoBaseFullyOccludedKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

extension EnvironmentValues {
    var duoLayoutMetrics: DuoLayoutMetrics {
        get { self[DuoLayoutMetricsKey.self] }
        set { self[DuoLayoutMetricsKey.self] = newValue }
    }

    /// When non-nil, the current view is hosted inside a Duo overlay presentation (right-pane card or split map view).
    /// Calling this dismisses that presentation cleanly; otherwise views should fall back to `@Environment(\.dismiss)`.
    var duoDismiss: (() -> Void)? {
        get { self[DuoDismissActionKey.self] }
        set { self[DuoDismissActionKey.self] = newValue }
    }

    var duoPresentationCoordinator: DuoPresentationCoordinator? {
        get { self[DuoPresentationCoordinatorKey.self] }
        set { self[DuoPresentationCoordinatorKey.self] = newValue }
    }

    var duoBaseRightPaneOccluded: Bool {
        get { self[DuoBaseRightPaneOccludedKey.self] }
        set { self[DuoBaseRightPaneOccludedKey.self] = newValue }
    }

    var duoBaseRightPaneOpaqueCovered: Bool {
        get { self[DuoBaseRightPaneOpaqueCoveredKey.self] }
        set { self[DuoBaseRightPaneOpaqueCoveredKey.self] = newValue }
    }

    var duoBaseFullyOccluded: Bool {
        get { self[DuoBaseFullyOccludedKey.self] }
        set { self[DuoBaseFullyOccludedKey.self] = newValue }
    }
}

// MARK: - Presentation Coordinator

enum DuoPresentationStyle: Equatable, Sendable {
    /// Card appears strictly on the right screen while keeping the left screen's map visible and interactive.
    case rightPane
    /// View supplies its own map on the left screen and card/controls on the right screen via `DuoMapSplitView`.
    case fullDuoSplit
}

enum DuoCardDetent: Equatable, Sendable {
    /// Fills the right pane cleanly below the top safe area.
    case large
    /// Bottom-anchored medium sheet on the right pane (~68% height, clamped cleanly).
    case medium
    /// Bottom-anchored compact sheet on the right pane (for short prompts like Organize GPX).
    case compact
}

enum DuoCompactPresentationStyle: Equatable, Sendable {
    case sheet
    case fullScreenCover
}

struct DuoPresentationEntry: Identifiable {
    let id: UUID
    let style: DuoPresentationStyle
    let detent: DuoCardDetent
    let allowsBackdropDismiss: Bool
    let dismissAction: () -> Void
    let contentBuilder: () -> AnyView
}

@MainActor
final class DuoPresentationCoordinator: ObservableObject {
    @Published private(set) var entries: [DuoPresentationEntry] = []
    /// Live reference-typed mirror of whether side-by-side Duo mode is currently active,
    /// avoiding stale value-type struct captures during UIKit sheet/fullScreenCover dismissals.
    var isSideBySide: Bool = false

    func present(_ entry: DuoPresentationEntry) {
        if let index = entries.firstIndex(where: { $0.id == entry.id }) {
            entries[index] = entry
        } else {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.9)) {
                entries.append(entry)
            }
        }
    }

    func remove(id: UUID) {
        guard entries.contains(where: { $0.id == id }) else { return }
        withAnimation(.spring(response: 0.26, dampingFraction: 0.92)) {
            entries.removeAll { $0.id == id }
        }
    }

    func removeAll() {
        guard !entries.isEmpty else { return }
        withAnimation(.easeOut(duration: 0.2)) {
            entries.removeAll()
        }
    }
}

// MARK: - Workspace Root & Overlay Host

struct DuoWorkspaceRoot<Content: View>: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @StateObject private var coordinator = DuoPresentationCoordinator()

    @State private var measuredWindowSize: CGSize = .zero
    @State private var measuredDivisionRects: [DuoDivisionRect] = []

    let content: (DuoLayoutMetrics) -> Content

    init(@ViewBuilder content: @escaping (DuoLayoutMetrics) -> Content) {
        self.content = content
    }

    var body: some View {
        GeometryReader { proxy in
            // Width never shrinks for the software keyboard, so always react to width changes immediately
            // (e.g. folding/unfolding iPhone Duo). Only preserve the taller keyboard-invariant height when
            // width is unchanged so opening the keyboard never collapses side-by-side mode.
            let isSameWidth = abs(measuredWindowSize.width - proxy.size.width) < 1
            let effectiveHeight = (isSameWidth && measuredWindowSize.height > proxy.size.height)
                ? measuredWindowSize.height
                : proxy.size.height
            let effectiveSize = CGSize(width: proxy.size.width, height: effectiveHeight)
            let liveDivisions = DuoLayoutMetrics.divisionRects(from: proxy)
            let effectiveDivisions = !liveDivisions.isEmpty
                ? liveDivisions
                : (isSameWidth ? measuredDivisionRects : [])

            let metrics = DuoLayoutMetrics.resolve(
                containerSize: effectiveSize,
                horizontalSizeClass: horizontalSizeClass,
                verticalSizeClass: verticalSizeClass,
                safeAreaInsets: proxy.safeAreaInsets,
                divisionRects: effectiveDivisions
            )
            let _ = { coordinator.isSideBySide = metrics.isSideBySide }()

            let isBaseFullyOccluded = metrics.isSideBySide && coordinator.entries.contains(where: { $0.style == .fullDuoSplit })
            let isBaseRightPaneOccluded = metrics.isSideBySide && !coordinator.entries.isEmpty
            let isBaseRightPaneOpaqueCovered = metrics.isSideBySide && coordinator.entries.contains(where: { $0.style == .fullDuoSplit || $0.detent == .large })

            ZStack {
                content(metrics)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .environment(\.duoBaseRightPaneOccluded, isBaseRightPaneOccluded)
                    .environment(\.duoBaseRightPaneOpaqueCovered, isBaseRightPaneOpaqueCovered)
                    .environment(\.duoBaseFullyOccluded, isBaseFullyOccluded)
                    .allowsHitTesting(!isBaseFullyOccluded)
                    .accessibilityHidden(isBaseFullyOccluded)

                if metrics.isSideBySide {
                    DuoPresentationOverlayHost(
                        coordinator: coordinator,
                        metrics: metrics
                    )
                    .environment(\.duoBaseRightPaneOccluded, false)
                    .environment(\.duoBaseRightPaneOpaqueCovered, false)
                    .environment(\.duoBaseFullyOccluded, false)
                }
            }
            .environment(\.duoLayoutMetrics, metrics)
            .environment(\.duoPresentationCoordinator, coordinator)
            .duoHorizontalToolbar()
        }
        .background {
            // Measure keyboard-invariant window bounds and physical division regions so opening the
            // software keyboard on iPhone Duo never collapses the side-by-side split layout.
            GeometryReader { windowProxy in
                Color.clear
                    .onAppear {
                        updateWindowMeasurement(from: windowProxy)
                    }
                    .onChange(of: windowProxy.size) { _, _ in
                        updateWindowMeasurement(from: windowProxy)
                    }
                    .modifier(DuoHingeObserverModifier {
                        updateWindowMeasurement(from: windowProxy)
                    })
            }
            .ignoresSafeArea(.keyboard)
        }
    }

    private func updateWindowMeasurement(from proxy: GeometryProxy) {
        let newSize = proxy.size
        let newDivisions = DuoLayoutMetrics.divisionRects(from: proxy)
        if measuredWindowSize != newSize {
            measuredWindowSize = newSize
        }
        if measuredDivisionRects != newDivisions {
            measuredDivisionRects = newDivisions
        }
    }
}

private struct DuoHingeObserverModifier: ViewModifier {
    let onChange: () -> Void

    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            content.onHingeChange { _, newContext in
                if let hinge = newContext.hinge {
                    LogManager.shared.logData(
                        context: "DuoLayout",
                        content: "Device hinge changed. status=\(hinge.status), angle=\(hinge.angle.degrees)deg",
                        verbosity: 3
                    )
                }
                onChange()
            }
        } else {
            content
        }
    }
}

private struct DuoPresentationOverlayHost: View {
    @ObservedObject var coordinator: DuoPresentationCoordinator
    let metrics: DuoLayoutMetrics

    var body: some View {
        ZStack {
            ForEach(Array(coordinator.entries.enumerated()), id: \.element.id) { index, entry in
                let higherEntries = index + 1 < coordinator.entries.count
                    ? Array(coordinator.entries[(index + 1)...])
                    : []
                let isCoveredByHigherEntry = !higherEntries.isEmpty
                let isOpaqueCoveredByHigherEntry = higherEntries.contains {
                    $0.style == .fullDuoSplit || $0.detent == .large
                }
                DuoOverlayLayerView(entry: entry, metrics: metrics)
                    .zIndex(Double(index + 1))
                    .allowsHitTesting(!isCoveredByHigherEntry)
                    .accessibilityHidden(isCoveredByHigherEntry)
                    .opacity(isOpaqueCoveredByHigherEntry ? 0 : 1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct DuoOverlayLayerView: View {
    let entry: DuoPresentationEntry
    let metrics: DuoLayoutMetrics

    var body: some View {
        switch entry.style {
        case .rightPane:
            HStack(spacing: 0) {
                // Keep the left screen's map completely visible and interactive.
                Color.clear
                    .frame(width: metrics.leftPaneWidth + metrics.dividerWidth)
                    .allowsHitTesting(false)

                if entry.detent == .large {
                    // Full-height right-screen panel: fills edge-to-edge cleanly into trailing/bottom safe areas
                    // while letting NavigationStack/List/Form respect the iPhone Duo vertical status bar natively.
                    entry.contentBuilder()
                        .environment(\.duoDismiss, entry.dismissAction)
                        .duoHorizontalToolbar()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(
                            Color(.systemGroupedBackground)
                                .ignoresSafeArea(.container, edges: [.top, .bottom, .trailing])
                        )
                        .accessibilityAddTraits(.isModal)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                } else {
                    ZStack(alignment: .bottom) {
                        Color.black.opacity(0.28)
                            .ignoresSafeArea(.container, edges: [.top, .bottom, .trailing])
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if entry.allowsBackdropDismiss {
                                    entry.dismissAction()
                                }
                            }

                        DuoRightPaneCardShell(detent: entry.detent, metrics: metrics) {
                            entry.contentBuilder()
                                .environment(\.duoDismiss, entry.dismissAction)
                                .duoHorizontalToolbar()
                        }
                        .accessibilityAddTraits(.isModal)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        case .fullDuoSplit:
            entry.contentBuilder()
                .environment(\.duoDismiss, entry.dismissAction)
                .duoHorizontalToolbar()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(.systemGroupedBackground).ignoresSafeArea())
                .accessibilityAddTraits(.isModal)
                .transition(.opacity)
        }
    }
}

private struct DuoRightPaneCardShell<Content: View>: View {
    let detent: DuoCardDetent
    let metrics: DuoLayoutMetrics
    let content: Content

    init(detent: DuoCardDetent, metrics: DuoLayoutMetrics, @ViewBuilder content: () -> Content) {
        self.detent = detent
        self.metrics = metrics
        self.content = content()
    }

    private var preferredMaxHeight: CGFloat {
        let available = max(320, metrics.containerSize.height - 16)
        switch detent {
        case .large:
            return available
        case .medium:
            return min(available, max(540, available * 0.88))
        case .compact:
            return min(available, max(300, min(380, available * 0.62)))
        }
    }

    var body: some View {
        let cardShape = RoundedRectangle(cornerRadius: 24, style: .continuous)

        VStack(spacing: 0) {
            Capsule()
                .fill(Color(.tertiaryLabel))
                .frame(width: 36, height: 5)
                .padding(.top, 8)
                .padding(.bottom, 4)

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity)
        .frame(height: preferredMaxHeight)
        .background(Color(.systemBackground))
        .clipShape(cardShape)
        .overlay(
            cardShape
                .stroke(Color(.separator).opacity(0.35), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.18), radius: 18, x: 0, y: 4)
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
    }
}

// MARK: - Split Divider & Map-Left / Card-Right Container

struct DuoSplitDivider: View {
    let width: CGFloat
    let isActiveHinge: Bool

    var body: some View {
        Rectangle()
            .fill(Color(.separator))
            .frame(width: max(1, width))
            .ignoresSafeArea(.container, edges: [.top, .bottom])
    }
}

/// Reusable Duo split container that places a view's Map strictly on the LEFT screen
/// and its form/list/card strictly on the RIGHT screen.
struct DuoMapSplitView<MapContent: View, RightContent: View>: View {
    @Environment(\.duoLayoutMetrics) private var metrics
    @Environment(\.duoBaseRightPaneOccluded) private var isRightPaneOccluded
    @Environment(\.duoBaseRightPaneOpaqueCovered) private var isRightPaneOpaqueCovered
    @Environment(\.duoBaseFullyOccluded) private var isBaseFullyOccluded
    let mapIgnoresTopSafeArea: Bool
    let rightBackground: Color
    let mapContent: MapContent
    let rightContent: RightContent

    init(
        mapIgnoresTopSafeArea: Bool = true,
        rightBackground: Color = Color(.systemGroupedBackground),
        @ViewBuilder map: () -> MapContent,
        @ViewBuilder content: () -> RightContent
    ) {
        self.mapIgnoresTopSafeArea = mapIgnoresTopSafeArea
        self.rightBackground = rightBackground
        self.mapContent = map()
        self.rightContent = content()
    }

    var body: some View {
        HStack(spacing: 0) {
            if mapIgnoresTopSafeArea {
                mapContent
                    .frame(width: metrics.leftPaneWidth)
                    .frame(maxHeight: .infinity)
                    .ignoresSafeArea(.container, edges: [.top, .leading])
                    .allowsHitTesting(!isBaseFullyOccluded)
                    .accessibilityHidden(isBaseFullyOccluded)
            } else {
                mapContent
                    .frame(width: metrics.leftPaneWidth)
                    .frame(maxHeight: .infinity)
                    .clipped()
                    .allowsHitTesting(!isBaseFullyOccluded)
                    .accessibilityHidden(isBaseFullyOccluded)
            }

            DuoSplitDivider(
                width: metrics.dividerWidth,
                isActiveHinge: metrics.hasActiveVerticalHinge
            )

            rightContent
                .duoHorizontalToolbar()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    rightBackground
                        .ignoresSafeArea(.container, edges: [.top, .bottom, .trailing])
                )
                .allowsHitTesting(!isRightPaneOccluded)
                .accessibilityHidden(isRightPaneOccluded)
                .opacity(isRightPaneOpaqueCovered ? 0 : 1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension View {
    /// Prevents iOS 27+ iPhone Duo from relocating NavigationStack toolbar buttons into the system
    /// vertical side bar, keeping Back/Done/Cancel/Save/action buttons reliably inside each pane's bar.
    @ViewBuilder
    func duoHorizontalToolbar() -> some View {
        if #available(iOS 27.1, *) {
            self.toolbarVerticalBehavior(.disabled)
        } else {
            self
        }
    }
}

// MARK: - Adaptive Duo Presentation Modifiers (Bool & Item)

private struct DuoBoolPresentationModifier<PresentedContent: View>: ViewModifier {
    @Environment(\.duoLayoutMetrics) private var metrics
    @Environment(\.duoPresentationCoordinator) private var coordinator

    @Binding var isPresented: Bool
    let style: DuoPresentationStyle
    let detent: DuoCardDetent
    let compactStyle: DuoCompactPresentationStyle
    let allowsBackdropDismiss: Bool
    let onDismiss: (() -> Void)?
    let presentedContent: () -> PresentedContent

    @State private var activePresentationID: UUID?
    @State private var compactIsPresented: Bool = false
    @State private var suppressingCompactDismissal: Bool = false

    private var usesDuoOverlay: Bool {
        metrics.isSideBySide && coordinator != nil
    }

    func body(content: Content) -> some View {
        Group {
            if compactStyle == .fullScreenCover {
                content
                    .fullScreenCover(isPresented: $compactIsPresented, onDismiss: handleCompactDismiss) {
                        presentedContent()
                    }
            } else {
                content
                    .sheet(isPresented: $compactIsPresented, onDismiss: handleCompactDismiss) {
                        presentedContent()
                    }
            }
        }
        .onAppear {
            syncPresentation(isPresented: isPresented, usesDuoOverlay: usesDuoOverlay)
        }
        .onChange(of: isPresented) { _, newValue in
            syncPresentation(isPresented: newValue, usesDuoOverlay: usesDuoOverlay)
        }
        .onChange(of: compactIsPresented) { _, newCompactValue in
            if !newCompactValue {
                let liveIsSideBySide = coordinator?.isSideBySide ?? metrics.isSideBySide
                if !suppressingCompactDismissal && !liveIsSideBySide && isPresented {
                    isPresented = false
                }
            }
        }
        .onChange(of: usesDuoOverlay) { _, newUsesOverlay in
            if newUsesOverlay {
                if compactIsPresented {
                    suppressingCompactDismissal = true
                    compactIsPresented = false
                }
                if isPresented && activePresentationID == nil {
                    pushDuoEntry()
                }
            } else {
                closeDuoPresentation(notifyDismiss: false)
                if isPresented {
                    suppressingCompactDismissal = false
                    DispatchQueue.main.async {
                        let liveIsSideBySide = coordinator?.isSideBySide ?? metrics.isSideBySide
                        if !liveIsSideBySide && isPresented {
                            compactIsPresented = true
                        }
                    }
                }
            }
        }
        .onDisappear {
            closeDuoPresentation(notifyDismiss: false)
        }
    }

    private func handleCompactDismiss() {
        let wasSuppressed = suppressingCompactDismissal
        suppressingCompactDismissal = false
        let liveIsSideBySide = coordinator?.isSideBySide ?? metrics.isSideBySide
        if !wasSuppressed && !liveIsSideBySide {
            if isPresented {
                isPresented = false
            }
            onDismiss?()
        }
    }

    private func syncPresentation(isPresented: Bool, usesDuoOverlay: Bool) {
        if usesDuoOverlay {
            if compactIsPresented {
                suppressingCompactDismissal = true
                compactIsPresented = false
            }
            if isPresented {
                if activePresentationID == nil {
                    pushDuoEntry()
                }
            } else {
                closeDuoPresentation(notifyDismiss: true)
            }
        } else {
            closeDuoPresentation(notifyDismiss: false)
            if isPresented {
                suppressingCompactDismissal = false
                if !compactIsPresented {
                    compactIsPresented = true
                }
            } else if compactIsPresented {
                compactIsPresented = false
            }
        }
    }

    private func pushDuoEntry() {
        guard let coordinator else { return }
        let entryID = UUID()
        activePresentationID = entryID
        let entry = DuoPresentationEntry(
            id: entryID,
            style: style,
            detent: detent,
            allowsBackdropDismiss: allowsBackdropDismiss,
            dismissAction: {
                closeDuoPresentation(notifyDismiss: true)
                isPresented = false
            },
            contentBuilder: {
                AnyView(presentedContent())
            }
        )
        coordinator.present(entry)
    }

    private func closeDuoPresentation(notifyDismiss: Bool) {
        guard let id = activePresentationID else { return }
        activePresentationID = nil
        coordinator?.remove(id: id)
        if notifyDismiss {
            onDismiss?()
        }
    }
}

private struct DuoItemPresentationModifier<Item: Identifiable, PresentedContent: View>: ViewModifier {
    @Environment(\.duoLayoutMetrics) private var metrics
    @Environment(\.duoPresentationCoordinator) private var coordinator

    @Binding var item: Item?
    let styleProvider: (Item) -> DuoPresentationStyle
    let detent: DuoCardDetent
    let compactStyle: DuoCompactPresentationStyle
    let allowsBackdropDismiss: Bool
    let onDismiss: (() -> Void)?
    let presentedContent: (Item) -> PresentedContent

    @State private var activePresentationID: UUID?
    @State private var activeItemID: Item.ID?
    @State private var compactItem: Item?
    @State private var suppressingCompactDismissal: Bool = false

    private var usesDuoOverlay: Bool {
        metrics.isSideBySide && coordinator != nil
    }

    func body(content: Content) -> some View {
        Group {
            if compactStyle == .fullScreenCover {
                content
                    .fullScreenCover(item: $compactItem, onDismiss: handleCompactDismiss) { currentItem in
                        presentedContent(currentItem)
                    }
            } else {
                content
                    .sheet(item: $compactItem, onDismiss: handleCompactDismiss) { currentItem in
                        presentedContent(currentItem)
                    }
            }
        }
        .onAppear {
            syncPresentation(item: item, usesDuoOverlay: usesDuoOverlay)
        }
        .onChange(of: item?.id) { _, _ in
            syncPresentation(item: item, usesDuoOverlay: usesDuoOverlay)
        }
        .onChange(of: compactItem?.id) { _, newCompactID in
            if newCompactID == nil {
                let liveIsSideBySide = coordinator?.isSideBySide ?? metrics.isSideBySide
                if !suppressingCompactDismissal && !liveIsSideBySide && item != nil {
                    item = nil
                }
            }
        }
        .onChange(of: usesDuoOverlay) { _, newUsesOverlay in
            if newUsesOverlay {
                if compactItem != nil {
                    suppressingCompactDismissal = true
                    compactItem = nil
                }
                if let current = item, activePresentationID == nil {
                    pushDuoEntry(for: current)
                }
            } else {
                closeDuoPresentation(notifyDismiss: false)
                if let current = item {
                    suppressingCompactDismissal = false
                    DispatchQueue.main.async {
                        let liveIsSideBySide = coordinator?.isSideBySide ?? metrics.isSideBySide
                        if !liveIsSideBySide, let latest = item, latest.id == current.id {
                            compactItem = latest
                        }
                    }
                }
            }
        }
        .onDisappear {
            closeDuoPresentation(notifyDismiss: false)
        }
    }

    private func handleCompactDismiss() {
        let wasSuppressed = suppressingCompactDismissal
        suppressingCompactDismissal = false
        let liveIsSideBySide = coordinator?.isSideBySide ?? metrics.isSideBySide
        if !wasSuppressed && !liveIsSideBySide {
            if item != nil {
                item = nil
            }
            onDismiss?()
        }
    }

    private func syncPresentation(item: Item?, usesDuoOverlay: Bool) {
        if usesDuoOverlay {
            if compactItem != nil {
                suppressingCompactDismissal = true
                compactItem = nil
            }
            if let current = item {
                if activeItemID != current.id || activePresentationID == nil {
                    if activePresentationID != nil {
                        closeDuoPresentation(notifyDismiss: true)
                    }
                    pushDuoEntry(for: current)
                }
            } else {
                closeDuoPresentation(notifyDismiss: true)
            }
        } else {
            closeDuoPresentation(notifyDismiss: false)
            if let current = item {
                suppressingCompactDismissal = false
                if compactItem?.id != current.id {
                    compactItem = current
                }
            } else if compactItem != nil {
                compactItem = nil
            }
        }
    }

    private func pushDuoEntry(for currentItem: Item) {
        guard let coordinator else { return }
        let entryID = UUID()
        activePresentationID = entryID
        activeItemID = currentItem.id
        let resolvedStyle = styleProvider(currentItem)
        let entry = DuoPresentationEntry(
            id: entryID,
            style: resolvedStyle,
            detent: detent,
            allowsBackdropDismiss: allowsBackdropDismiss,
            dismissAction: {
                closeDuoPresentation(notifyDismiss: true)
                item = nil
            },
            contentBuilder: {
                AnyView(presentedContent(currentItem))
            }
        )
        coordinator.present(entry)
    }

    private func closeDuoPresentation(notifyDismiss: Bool) {
        guard let id = activePresentationID else { return }
        activePresentationID = nil
        activeItemID = nil
        coordinator?.remove(id: id)
        if notifyDismiss {
            onDismiss?()
        }
    }
}

extension View {
    /// Presents content as a native `.sheet` / `.fullScreenCover` on compact screens,
    /// and as a right-screen card or left-map/right-card split view on iPhone Duo / regular dual-pane layouts.
    func duoSheet<Content: View>(
        isPresented: Binding<Bool>,
        style: DuoPresentationStyle = .rightPane,
        detent: DuoCardDetent = .large,
        compactStyle: DuoCompactPresentationStyle = .sheet,
        allowsBackdropDismiss: Bool = true,
        onDismiss: (() -> Void)? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        modifier(
            DuoBoolPresentationModifier(
                isPresented: isPresented,
                style: style,
                detent: detent,
                compactStyle: compactStyle,
                allowsBackdropDismiss: allowsBackdropDismiss,
                onDismiss: onDismiss,
                presentedContent: content
            )
        )
    }

    /// Item-based variant of `duoSheet`.
    func duoSheet<Item: Identifiable, Content: View>(
        item: Binding<Item?>,
        style: DuoPresentationStyle = .rightPane,
        detent: DuoCardDetent = .large,
        compactStyle: DuoCompactPresentationStyle = .sheet,
        allowsBackdropDismiss: Bool = true,
        onDismiss: (() -> Void)? = nil,
        @ViewBuilder content: @escaping (Item) -> Content
    ) -> some View {
        modifier(
            DuoItemPresentationModifier(
                item: item,
                styleProvider: { _ in style },
                detent: detent,
                compactStyle: compactStyle,
                allowsBackdropDismiss: allowsBackdropDismiss,
                onDismiss: onDismiss,
                presentedContent: content
            )
        )
    }

    /// Dynamic-style item variant (e.g. `SplitItemView`, which has a map for tracks and no map for visits).
    func duoSheet<Item: Identifiable, Content: View>(
        item: Binding<Item?>,
        styleProvider: @escaping (Item) -> DuoPresentationStyle,
        detent: DuoCardDetent = .large,
        compactStyle: DuoCompactPresentationStyle = .sheet,
        allowsBackdropDismiss: Bool = true,
        onDismiss: (() -> Void)? = nil,
        @ViewBuilder content: @escaping (Item) -> Content
    ) -> some View {
        modifier(
            DuoItemPresentationModifier(
                item: item,
                styleProvider: styleProvider,
                detent: detent,
                compactStyle: compactStyle,
                allowsBackdropDismiss: allowsBackdropDismiss,
                onDismiss: onDismiss,
                presentedContent: content
            )
        )
    }
}

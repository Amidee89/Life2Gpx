import SwiftUI
import CoreLocation
import CoreMotion
import UserNotifications
import HealthKit

// MARK: - Onboarding Walkthrough View

struct OnboardingView: View {
    @EnvironmentObject var locationManager: LocationManager
    @ObservedObject private var workoutManager = WorkoutManager.shared
    @Environment(\.scenePhase) private var scenePhase

    let onFinish: () -> Void

    @Binding private var externalCurrentPage: Int?
    @State private var internalCurrentPage: Int = 0
    @State private var motionStatus: CMAuthorizationStatus = CMMotionActivityManager.authorizationStatus()
    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined
    @State private var isRequestingMotion = false
    @State private var isRequestingNotifications = false
    @State private var isRequestingHealthKit = false

    private let totalPages = 5

    private var currentPage: Int {
        get { externalCurrentPage ?? internalCurrentPage }
        nonmutating set {
            if externalCurrentPage != nil {
                externalCurrentPage = newValue
            } else {
                internalCurrentPage = newValue
            }
        }
    }

    private var currentPageBinding: Binding<Int> {
        Binding(
            get: { externalCurrentPage ?? internalCurrentPage },
            set: { newValue in
                if externalCurrentPage != nil {
                    externalCurrentPage = newValue
                } else {
                    internalCurrentPage = newValue
                }
            }
        )
    }

    init(onFinish: @escaping () -> Void) {
        self.onFinish = onFinish
        self._externalCurrentPage = .constant(nil)
    }

    init(currentPage: Binding<Int>, onFinish: @escaping () -> Void) {
        self.onFinish = onFinish
        self._externalCurrentPage = Binding(
            get: { currentPage.wrappedValue },
            set: { newValue in
                if let newValue {
                    currentPage.wrappedValue = newValue
                }
            }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            // Top bar with step counter and immediate Skip button
            HStack {
                HStack(spacing: 6) {
                    ForEach(0..<totalPages, id: \.self) { index in
                        Capsule()
                            .fill(index == currentPage ? Color.accentColor : Color.secondary.opacity(0.25))
                            .frame(width: index == currentPage ? 22 : 8, height: 8)
                            .animation(.easeInOut(duration: 0.2), value: currentPage)
                    }
                }

                Spacer()

                Button("Skip") {
                    completeOnboarding()
                }
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.secondary)
                .padding(.vertical, 6)
                .padding(.horizontal, 12)
                .background(Color(.tertiarySystemFill))
                .clipShape(Capsule())
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 8)

            TabView(selection: currentPageBinding) {
                welcomePage.tag(0)
                locationPage.tag(1)
                motionPage.tag(2)
                notificationsPage.tag(3)
                healthAndReadyPage.tag(4)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))

            // Footer navigation controls
            HStack(spacing: 12) {
                if currentPage > 0 {
                    Button(action: {
                        withAnimation(.easeInOut(duration: 0.25)) {
                            currentPage -= 1
                        }
                    }) {
                        Text("Back")
                            .font(.headline)
                            .frame(minWidth: 88)
                            .padding(.vertical, 14)
                            .background(Color(.secondarySystemBackground))
                            .foregroundColor(.primary)
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                    }
                }

                Button(action: {
                    if currentPage < totalPages - 1 {
                        withAnimation(.easeInOut(duration: 0.25)) {
                            currentPage += 1
                        }
                    } else {
                        completeOnboarding()
                    }
                }) {
                    Text(currentPage == totalPages - 1 ? "Start Using Life2Gpx" : "Continue")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Color.accentColor)
                        .foregroundColor(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 24)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .onAppear {
            refreshAllPermissionStatuses()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                refreshAllPermissionStatuses()
            }
        }
    }

    // MARK: - Page 0: Welcome

    private var welcomePage: some View {
        ScrollView {
            VStack(spacing: 20) {
                ZStack {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [Color.blue, Color.indigo],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 96, height: 96)
                        .shadow(color: Color.blue.opacity(0.28), radius: 12, y: 6)

                    Image(systemName: "map.fill")
                        .font(.system(size: 42, weight: .semibold))
                        .foregroundColor(.white)
                }
                .padding(.top, 20)

                VStack(spacing: 8) {
                    Text("Welcome to Life2Gpx")
                        .font(.title.bold())
                        .multilineTextAlignment(.center)

                    Text("Your automatic, privacy-first daily life diary — stored as standard open GPX files you truly own.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 8)

                VStack(alignment: .leading, spacing: 14) {
                    onboardingFeatureRow(
                        icon: "location.north.circle.fill",
                        color: .blue,
                        title: "Automatic Timeline & Places",
                        detail: "Detects visits and movement automatically in the background, matching places and classifying walking, cycling, transit, and drives."
                    )
                    onboardingFeatureRow(
                        icon: "doc.text.fill",
                        color: .green,
                        title: "100% Open Local GPX Files",
                        detail: "Every day is saved as a plain .gpx file on your device (with optional iCloud backup). No proprietary servers or lock-in."
                    )
                    onboardingFeatureRow(
                        icon: "slider.horizontal.3",
                        color: .orange,
                        title: "Full Editing & Rules Control",
                        detail: "Merge, split, group, customize activity rules, import Arc history, and share anonymized GPX or PDF reports."
                    )
                }
                .padding(18)
                .background(Color(.secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 18))
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
        }
    }

    // MARK: - Page 1: Location

    private var locationPage: some View {
        let status = locationManager.authorizationStatus
        let isReducedAccuracy = locationManager.accuracyAuthorization == .reducedAccuracy

        return permissionCard(
            icon: "location.fill",
            tint: .blue,
            title: "Location Access",
            badgeText: locationBadgeText(status: status, reducedAccuracy: isReducedAccuracy),
            badgeColor: locationBadgeColor(status: status, reducedAccuracy: isReducedAccuracy),
            summary: "Life2Gpx records your visits and routes into daily GPX files. Grant \"While Using App\" first, then upgrade to \"Always\" with Precise Location so recording keeps working cleanly in your pocket.",
            bullets: [
                ("clock.arrow.circlepath", "Background \"Always\" access prevents missing gaps when the screen is locked."),
                ("scope", "Precise Location ensures accurate place arrival detection and clean tracks."),
                ("lock.shield.fill", "Your coordinates never leave your device unless you enable iCloud backup or search a place.")
            ],
            actionSection: {
                VStack(spacing: 10) {
                    switch status {
                    case .notDetermined:
                        primaryActionButton(title: "Allow Location Access", icon: "location.fill", color: .blue) {
                            locationManager.requestWhenInUseAuthorization()
                        }
                    case .authorizedWhenInUse:
                        primaryActionButton(title: "Upgrade to Always Allow", icon: "location.circle.fill", color: .blue) {
                            locationManager.requestAlwaysAuthorization()
                        }
                        secondarySettingsButton(title: "Open iOS Location Settings")
                    case .authorizedAlways:
                        if isReducedAccuracy {
                            secondarySettingsButton(title: "Enable Precise Location in Settings")
                        } else {
                            grantedConfirmationBanner(text: "Always & Precise Location enabled")
                        }
                    case .denied, .restricted:
                        primaryActionButton(title: "Open iOS Settings", icon: "gear", color: .orange) {
                            openAppSettings()
                        }
                    @unknown default:
                        primaryActionButton(title: "Allow Location Access", icon: "location.fill", color: .blue) {
                            locationManager.requestWhenInUseAuthorization()
                        }
                    }
                }
            }
        )
    }

    // MARK: - Page 2: Motion & Fitness

    private var motionPage: some View {
        permissionCard(
            icon: "figure.walk.motion",
            tint: .green,
            title: "Motion & Fitness",
            badgeText: motionBadgeText,
            badgeColor: motionBadgeColor,
            summary: "Apple's low-power motion coprocessor counts your steps and distinguishes walking, running, cycling, and driving without draining battery.",
            bullets: [
                ("shoeprints.fill", "Records accurate step counts for both visits and movement tracks."),
                ("bicycle", "Feeds Life2Gpx's Activity Rules engine to classify tracks automatically."),
                ("battery.100", "Pinpoints when you actually start moving after being stationary.")
            ],
            actionSection: {
                if !CMMotionActivityManager.isActivityAvailable() && !CMPedometer.isStepCountingAvailable() {
                    Text("Motion sensors are not available on this device.")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                } else {
                    switch motionStatus {
                    case .authorized:
                        grantedConfirmationBanner(text: "Motion & Fitness enabled")
                    case .denied, .restricted:
                        primaryActionButton(title: "Open iOS Settings", icon: "gear", color: .orange) {
                            openAppSettings()
                        }
                    case .notDetermined:
                        primaryActionButton(
                            title: isRequestingMotion ? "Requesting…" : "Allow Motion & Fitness",
                            icon: "figure.walk",
                            color: .green
                        ) {
                            isRequestingMotion = true
                            locationManager.requestMotionPermission { newStatus in
                                motionStatus = newStatus
                                isRequestingMotion = false
                            }
                        }
                        .disabled(isRequestingMotion)
                    @unknown default:
                        EmptyView()
                    }
                }
            }
        )
    }

    // MARK: - Page 3: Notifications

    private var notificationsPage: some View {
        permissionCard(
            icon: "bell.badge.fill",
            tint: .orange,
            title: "Notifications",
            badgeText: notificationBadgeText,
            badgeColor: notificationBadgeColor,
            summary: "Stay effortlessly on top of your timeline with optional alerts that you can configure or turn off anytime in Settings.",
            bullets: [
                ("mappin.and.ellipse", "Unknown place & track check-ins: tap a notification to label them in seconds."),
                ("exclamationmark.shield.fill", "Dead Man's Switch alerts you if iOS ever suspends background tracking."),
                ("chart.bar.doc.horizontal", "Optional end-of-day activity and unknown-item recaps.")
            ],
            actionSection: {
                switch notificationStatus {
                case .authorized, .provisional, .ephemeral:
                    grantedConfirmationBanner(text: "Notifications enabled")
                case .denied:
                    primaryActionButton(title: "Open iOS Settings", icon: "gear", color: .orange) {
                        openAppSettings()
                    }
                case .notDetermined:
                    primaryActionButton(
                        title: isRequestingNotifications ? "Requesting…" : "Allow Notifications",
                        icon: "bell.fill",
                        color: .orange
                    ) {
                        isRequestingNotifications = true
                        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in
                            DispatchQueue.main.async {
                                isRequestingNotifications = false
                                refreshNotificationStatus()
                            }
                        }
                    }
                    .disabled(isRequestingNotifications)
                @unknown default:
                    EmptyView()
                }
            }
        )
    }

    // MARK: - Page 4: HealthKit (Optional) & Ready

    private var healthAndReadyPage: some View {
        permissionCard(
            icon: "heart.text.square.fill",
            tint: .pink,
            title: "Workouts (Optional)",
            badgeText: workoutManager.isAuthorized ? "Connected" : "Optional",
            badgeColor: workoutManager.isAuthorized ? .green : .secondary,
            summary: "Optionally allow read-only access to Apple Health workouts so Life2Gpx can split and tag your recorded runs, rides, swims, and hikes automatically.",
            bullets: [
                ("applewatch", "Matches Apple Watch and third-party HealthKit workouts to your GPS tracks."),
                ("eye.fill", "Strictly read-only — Life2Gpx never writes or modifies your Health data."),
                ("checkmark.seal.fill", "You're ready to go! You can change any permission or setting later in Options.")
            ],
            actionSection: {
                if !HKHealthStore.isHealthDataAvailable() {
                    Text("Apple Health is not available on this device.")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                } else if workoutManager.isAuthorized {
                    grantedConfirmationBanner(text: "HealthKit workouts connected")
                } else {
                    primaryActionButton(
                        title: isRequestingHealthKit ? "Requesting…" : "Connect Health Workouts",
                        icon: "heart.fill",
                        color: .pink
                    ) {
                        isRequestingHealthKit = true
                        workoutManager.requestAuthorization { _ in
                            DispatchQueue.main.async {
                                isRequestingHealthKit = false
                            }
                        }
                    }
                    .disabled(isRequestingHealthKit)
                }
            }
        )
    }

    // MARK: - Reusable Components

    private func onboardingFeatureRow(icon: String, color: Color, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundColor(color)
                .frame(width: 32, alignment: .center)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func permissionCard<Actions: View>(
        icon: String,
        tint: Color,
        title: String,
        badgeText: String,
        badgeColor: Color,
        summary: String,
        bullets: [(String, String)],
        @ViewBuilder actionSection: () -> Actions
    ) -> some View {
        ScrollView {
            VStack(spacing: 18) {
                ZStack {
                    Circle()
                        .fill(tint.opacity(0.15))
                        .frame(width: 84, height: 84)
                    Image(systemName: icon)
                        .font(.system(size: 36, weight: .semibold))
                        .foregroundColor(tint)
                }
                .padding(.top, 16)

                VStack(spacing: 8) {
                    Text(title)
                        .font(.title2.bold())
                        .multilineTextAlignment(.center)

                    Text(badgeText)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(badgeColor.opacity(0.15))
                        .foregroundColor(badgeColor)
                        .clipShape(Capsule())

                    Text(summary)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 4)
                }

                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(bullets.enumerated()), id: \.offset) { _, bullet in
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: bullet.0)
                                .font(.body)
                                .foregroundColor(tint)
                                .frame(width: 24, alignment: .center)
                                .padding(.top, 1)
                            Text(bullet.1)
                                .font(.footnote)
                                .foregroundColor(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(Color(.secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 16))

                actionSection()
                    .padding(.top, 4)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
        }
    }

    private func primaryActionButton(title: String, icon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                Text(title)
                    .fontWeight(.semibold)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .background(color.opacity(0.15))
            .foregroundColor(color)
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }

    private func secondarySettingsButton(title: String) -> some View {
        Button(action: openAppSettings) {
            Text(title)
                .font(.footnote.weight(.medium))
                .foregroundColor(.secondary)
        }
    }

    private func grantedConfirmationBanner(text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundColor(.green)
            Text(text)
                .font(.subheadline.weight(.medium))
                .foregroundColor(.green)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(Color.green.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Status Helpers

    private func locationBadgeText(status: CLAuthorizationStatus, reducedAccuracy: Bool) -> String {
        switch status {
        case .authorizedAlways:
            return reducedAccuracy ? "Always (Precise Off)" : "Always Allowed"
        case .authorizedWhenInUse:
            return "While Using App — Upgrade Recommended"
        case .denied:
            return "Denied"
        case .restricted:
            return "Restricted"
        case .notDetermined:
            return "Required"
        @unknown default:
            return "Required"
        }
    }

    private func locationBadgeColor(status: CLAuthorizationStatus, reducedAccuracy: Bool) -> Color {
        switch status {
        case .authorizedAlways:
            return reducedAccuracy ? .orange : .green
        case .authorizedWhenInUse:
            return .orange
        case .denied, .restricted:
            return .red
        case .notDetermined:
            return .blue
        @unknown default:
            return .blue
        }
    }

    private var motionBadgeText: String {
        switch motionStatus {
        case .authorized: return "Allowed"
        case .denied: return "Denied"
        case .restricted: return "Restricted"
        case .notDetermined: return "Recommended"
        @unknown default: return "Recommended"
        }
    }

    private var motionBadgeColor: Color {
        switch motionStatus {
        case .authorized: return .green
        case .denied, .restricted: return .red
        case .notDetermined: return .blue
        @unknown default: return .blue
        }
    }

    private var notificationBadgeText: String {
        switch notificationStatus {
        case .authorized, .provisional, .ephemeral: return "Allowed"
        case .denied: return "Denied"
        case .notDetermined: return "Recommended"
        @unknown default: return "Recommended"
        }
    }

    private var notificationBadgeColor: Color {
        switch notificationStatus {
        case .authorized, .provisional, .ephemeral: return .green
        case .denied: return .red
        case .notDetermined: return .blue
        @unknown default: return .blue
        }
    }

    private func refreshAllPermissionStatuses() {
        locationManager.refreshAuthorizationStatus()
        motionStatus = CMMotionActivityManager.authorizationStatus()
        refreshNotificationStatus()
    }

    private func refreshNotificationStatus() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            DispatchQueue.main.async {
                self.notificationStatus = settings.authorizationStatus
            }
        }
    }

    private func openAppSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    private func completeOnboarding() {
        SettingsManager.shared.hasCompletedOnboarding = true
        onFinish()
    }
}

// MARK: - Top Missing Basic Location Permission Warning Banner

struct MissingLocationPermissionBanner: View {
    let status: CLAuthorizationStatus
    let onAction: () -> Void

    private var message: String {
        switch status {
        case .denied:
            return "Location permission is denied — recording is paused."
        case .restricted:
            return "Location access is restricted on this device."
        default:
            return "Basic location permission is missing — recording is paused."
        }
    }

    private var actionTitle: String {
        switch status {
        case .denied, .restricted:
            return "Settings"
        default:
            return "Allow"
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "location.slash.fill")
                .font(.subheadline.weight(.bold))
                .foregroundColor(.white)

            Text(message)
                .font(.caption.weight(.semibold))
                .foregroundColor(.white)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 4)

            Button(action: onAction) {
                Text(actionTitle)
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.white)
                    .foregroundColor(.red)
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.red.opacity(0.92))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.2), radius: 5, y: 2)
        .padding(.horizontal, 12)
    }
}

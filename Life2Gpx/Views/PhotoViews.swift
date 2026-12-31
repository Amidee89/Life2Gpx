//
//  PhotoViews.swift
//  Life2Gpx
//
//  Created by Antigravity on 2026-06-29.
//

import SwiftUI
import Photos
import UIKit
import AVKit
import AVFoundation

private func photoScenePhaseDescription(_ phase: ScenePhase) -> String {
    switch phase {
    case .active:
        return "active"
    case .inactive:
        return "inactive"
    case .background:
        return "background"
    @unknown default:
        return "unknown"
    }
}

private func formatVideoDuration(_ duration: TimeInterval) -> String {
    let minutes = Int(duration) / 60
    let seconds = Int(duration) % 60
    return String(format: "%d:%02d", minutes, seconds)
}

struct TimelinePhotoAttachmentView: View {
    @Environment(\.openURL) private var openURL

    @ObservedObject var photoStore: TimelinePhotoStore

    let cacheKey: String
    let interval: DateInterval
    let displayMode: TimelinePictureDisplayMode
    let onOpenPhoto: (TimelinePhoto) -> Void

    private let mediumPhotoSize: CGFloat = 56
    private let mediumPhotoSpacing: CGFloat = 6
    private let largePhotoSpacing: CGFloat = 8
    private let mediaIconLeadingOffset: CGFloat = 88

    private var photos: [TimelinePhoto] {
        photoStore.photos(for: cacheKey)
    }

    private var hasLoadedPhotos: Bool {
        photoStore.hasLoadedPhotos(for: cacheKey)
    }

    var body: some View {
        Group {
            if photoStore.authorizationStatus == .denied || photoStore.authorizationStatus == .restricted {
                permissionButton
            } else if hasLoadedPhotos, !photos.isEmpty {
                switch displayMode {
                case .none:
                    EmptyView()
                case .small:
                    smallThumbnail
                case .medium:
                    mediumStrip
                case .large:
                    largeStrip
                }
            }
        }
    }

    private func loadPhotos() async {
        LogManager.shared.logData(
            context: TimelinePhotoLog.context,
            content: "Photo attachment load started. Mode: \(displayMode.rawValue), key: \(TimelinePhotoLog.shortKey(cacheKey)), auth: \(photoStore.authorizationStatus.timelineLogDescription), interval: \(TimelinePhotoLog.intervalString(interval))",
            verbosity: 4
        )
        await photoStore.loadPhotos(for: cacheKey, interval: interval)
        LogManager.shared.logData(
            context: TimelinePhotoLog.context,
            content: "Photo attachment load finished. Mode: \(displayMode.rawValue), key: \(TimelinePhotoLog.shortKey(cacheKey)), visible photos: \(photos.count), loaded: \(hasLoadedPhotos), auth: \(photoStore.authorizationStatus.timelineLogDescription)",
            verbosity: 4
        )
    }

    private var permissionButton: some View {
        Button(action: openPhotoSettings) {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color(.tertiarySystemFill))
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(Color.black.opacity(0.12), lineWidth: 0.5)
                Image(systemName: "photo.badge.exclamationmark")
                    .font(.title3)
                    .foregroundColor(.secondary)
            }
            .frame(width: permissionButtonSize, height: permissionButtonSize)
        }
        .buttonStyle(BorderlessButtonStyle())
        .accessibilityLabel("Open photo permission settings")
        .task(id: cacheKey) {
            LogManager.shared.logData(
                context: TimelinePhotoLog.context,
                content: "Photo permission button mounted. Mode: \(displayMode.rawValue), key: \(TimelinePhotoLog.shortKey(cacheKey)), auth: \(photoStore.authorizationStatus.timelineLogDescription)",
                verbosity: 4
            )
        }
    }

    private var permissionButtonSize: CGFloat {
        displayMode == .small ? 44 : 56
    }

    private func openPhotoSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else {
            LogManager.shared.logData(
                context: TimelinePhotoLog.context,
                content: "Could not build app settings URL for photo permissions.",
                verbosity: 4
            )
            return
        }
        LogManager.shared.logData(
            context: TimelinePhotoLog.context,
            content: "Opening app settings from photo permission button.",
            verbosity: 4
        )
        openURL(url)
    }

    @ViewBuilder
    private var smallThumbnail: some View {
        if let photo = photos.first {
            Button(action: {
                onOpenPhoto(photo)
            }) {
                TimelineSquarePhoto(photo: photo, photoStore: photoStore, size: 44)
            }
            .buttonStyle(BorderlessButtonStyle())
            .accessibilityLabel("Show picture")
        }
    }

    @ViewBuilder
    private var mediumStrip: some View {
        if !photos.isEmpty {
            GeometryReader { proxy in
                let contentWidth = mediumContentWidth(count: photos.count)
                let leadingPadding = mediaLeadingPadding(containerWidth: proxy.size.width, contentWidth: contentWidth)

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: mediumPhotoSpacing) {
                        ForEach(photos) { photo in
                            Button(action: {
                                onOpenPhoto(photo)
                            }) {
                                TimelineSquarePhoto(photo: photo, photoStore: photoStore, size: mediumPhotoSize)
                            }
                            .buttonStyle(BorderlessButtonStyle())
                            .accessibilityLabel("Show picture")
                        }
                    }
                    .padding(.leading, leadingPadding)
                    .padding(.vertical, 2)
                }
            }
            .frame(height: mediumPhotoSize + 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func mediumContentWidth(count: Int) -> CGFloat {
        guard count > 0 else { return 0 }
        return CGFloat(count) * mediumPhotoSize + CGFloat(count - 1) * mediumPhotoSpacing
    }

    @ViewBuilder
    private var largeStrip: some View {
        if !photos.isEmpty {
            let height = max(72, min(110, ActiveDisplayMetrics.screenBounds.height * 0.10))
            GeometryReader { proxy in
                let contentWidth = largeContentWidth(height: height)
                let leadingPadding = mediaLeadingPadding(containerWidth: proxy.size.width, contentWidth: contentWidth)

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: largePhotoSpacing) {
                        ForEach(photos) { photo in
                            Button(action: {
                                onOpenPhoto(photo)
                            }) {
                                TimelineLargePhotoThumbnail(photo: photo, photoStore: photoStore, height: height)
                            }
                            .buttonStyle(BorderlessButtonStyle())
                            .accessibilityLabel("Show picture")
                        }
                    }
                    .padding(.leading, leadingPadding)
                    .padding(.vertical, 2)
                }
            }
            .frame(height: height + 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func largeContentWidth(height: CGFloat) -> CGFloat {
        let imageWidth = photos.reduce(CGFloat.zero) { partialResult, photo in
            partialResult + height * photo.aspectRatio
        }
        let spacingWidth = CGFloat(max(photos.count - 1, 0)) * largePhotoSpacing
        return imageWidth + spacingWidth
    }

    private func mediaLeadingPadding(containerWidth: CGFloat, contentWidth: CGFloat) -> CGFloat {
        let leadingOffset = min(mediaIconLeadingOffset, max(containerWidth, 0))
        let remainingWidthAfterIcon = max(containerWidth - leadingOffset, 0)
        return contentWidth >= remainingWidthAfterIcon ? 0 : leadingOffset
    }
}

struct TimelineSquarePhoto: View {
    @Environment(\.scenePhase) private var scenePhase

    let photo: TimelinePhoto
    let photoStore: TimelinePhotoStore
    let size: CGFloat

    @State private var loadedImage: UIImage?

    private var displaySize: CGSize {
        CGSize(width: size, height: size)
    }

    private var displayImage: UIImage? {
        loadedImage ?? photoStore.thumbnail(for: photo, displaySize: displaySize, contentMode: .aspectFill)
    }

    var body: some View {
        Group {
            if let image = displayImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Color(.tertiarySystemFill)
                    .overlay {
                        Image(systemName: "photo")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
            }
        }
        .frame(width: size, height: size)
        .clipped()
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(Color.black.opacity(0.12), lineWidth: 0.5)
        )
        .overlay(alignment: .bottomLeading) {
            if photo.isVideo {
                HStack(spacing: 3) {
                    Image(systemName: "video.fill")
                    if photo.duration > 0 {
                        Text(formatVideoDuration(photo.duration))
                    }
                }
                .font(.system(size: 8, weight: .semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 3)
                .padding(.vertical, 1.5)
                .background(Color.black.opacity(0.45))
                .cornerRadius(3)
                .padding(3)
            }
        }
        .task(id: "\(photo.id)-\(Int(size))-\(photoScenePhaseDescription(scenePhase))") {
            if scenePhase == .active, loadedImage == nil {
                loadedImage = await photoStore.loadThumbnail(for: photo, displaySize: displaySize, contentMode: .aspectFill)
            }
        }
    }
}

struct TimelineLargePhotoThumbnail: View {
    @Environment(\.scenePhase) private var scenePhase

    let photo: TimelinePhoto
    let photoStore: TimelinePhotoStore
    let height: CGFloat

    @State private var loadedImage: UIImage?

    private var displaySize: CGSize {
        CGSize(width: height * photo.aspectRatio, height: height)
    }

    private var displayImage: UIImage? {
        loadedImage ?? photoStore.thumbnail(for: photo, displaySize: displaySize, contentMode: .aspectFit)
    }

    var body: some View {
        Group {
            if let image = displayImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                Color(.tertiarySystemFill)
                    .overlay {
                        Image(systemName: "photo")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
            }
        }
        .frame(width: displaySize.width, height: displaySize.height)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(Color.black.opacity(0.12), lineWidth: 0.5)
        )
        .overlay(alignment: .bottomLeading) {
            if photo.isVideo {
                HStack(spacing: 3) {
                    Image(systemName: "video.fill")
                    if photo.duration > 0 {
                        Text(formatVideoDuration(photo.duration))
                    }
                }
                .font(.system(size: 9, weight: .semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .background(Color.black.opacity(0.45))
                .cornerRadius(4)
                .padding(4)
            }
        }
        .task(id: "\(photo.id)-\(Int(displaySize.width))x\(Int(displaySize.height))-\(photoScenePhaseDescription(scenePhase))") {
            if scenePhase == .active, loadedImage == nil {
                loadedImage = await photoStore.loadThumbnail(for: photo, displaySize: displaySize, contentMode: .aspectFit)
            }
        }
    }
}

struct TimelinePhotoViewer: View {
    @Environment(\.dismiss) private var dismiss

    let photos: [TimelinePhoto]
    let initialPhotoID: String?
    @ObservedObject var photoStore: TimelinePhotoStore

    var body: some View {
        NavigationStack {
            if let firstPhoto = (initialPhotoID.flatMap { id in photos.first(where: { $0.id == id }) }) ?? photos.first {
                TimelinePhotoDetailView(
                    photos: photos,
                    initialPhotoID: firstPhoto.id,
                    photoStore: photoStore,
                    onClose: {
                        dismiss()
                    },
                    leadingCloseTitle: "Back",
                    trailingCloseTitle: nil
                )
            } else {
                ContentUnavailableView("Picture unavailable", systemImage: "photo")
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Back") {
                                dismiss()
                            }
                        }
                    }
            }
        }
    }
}

struct TimelinePhotoDetailView: View {
    @Environment(\.scenePhase) private var scenePhase

    let photos: [TimelinePhoto]
    let initialPhotoID: String
    @ObservedObject var photoStore: TimelinePhotoStore
    let onClose: () -> Void
    let leadingCloseTitle: String?
    let trailingCloseTitle: String?

    @State private var showingShareSheet = false
    @State private var selectedPhotoID: String
    @State private var loadedFullImagePhotoID: String?
    @State private var fullImage: UIImage?
    @State private var isLoadingFullImage = false
    @State private var fullImageLoadFailed = false
    @State private var player: AVPlayer? = nil
    @State private var isPlayingVideo = false
    @State private var isLoadingVideo = false

    init(
        photos: [TimelinePhoto],
        initialPhotoID: String,
        photoStore: TimelinePhotoStore,
        onClose: @escaping () -> Void,
        leadingCloseTitle: String?,
        trailingCloseTitle: String?
    ) {
        self.photos = photos
        self.initialPhotoID = initialPhotoID
        self.photoStore = photoStore
        self.onClose = onClose
        self.leadingCloseTitle = leadingCloseTitle
        self.trailingCloseTitle = trailingCloseTitle
        _selectedPhotoID = State(initialValue: initialPhotoID)
    }

    private var currentPhoto: TimelinePhoto? {
        photos.first(where: { $0.id == selectedPhotoID }) ?? photos.first
    }

    private var currentPhotoIndex: Int? {
        guard let currentPhoto else { return nil }
        return photos.firstIndex(where: { $0.id == currentPhoto.id })
    }

    private var displayImage: UIImage? {
        guard let currentPhoto else { return nil }
        return (loadedFullImagePhotoID == currentPhoto.id ? fullImage : nil)
            ?? photoStore.fullImage(for: currentPhoto)
            ?? photoStore.previewImage(for: currentPhoto)
    }

    private var canShareFullImage: Bool {
        guard let currentPhoto else { return false }
        return (loadedFullImagePhotoID == currentPhoto.id && fullImage != nil) || photoStore.fullImage(for: currentPhoto) != nil
    }

    private var canShowPreviousPhoto: Bool {
        guard let currentPhotoIndex else { return false }
        return currentPhotoIndex > 0
    }

    private var canShowNextPhoto: Bool {
        guard let currentPhotoIndex else { return false }
        return currentPhotoIndex < photos.index(before: photos.endIndex)
    }
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            ZStack {
                if let displayImage, let currentPhoto {
                    TimelineZoomableImageView(
                        image: displayImage,
                        photoID: currentPhoto.id,
                        onDismissRequest: onClose,
                        onShowPreviousPhoto: canShowPreviousPhoto ? showPreviousPhoto : nil,
                        onShowNextPhoto: canShowNextPhoto ? showNextPhoto : nil
                    )
                }

                if isPlayingVideo, let player {
                    VideoPlayer(player: player)
                        .onAppear {
                            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
                            try? AVAudioSession.sharedInstance().setActive(true)
                            player.play()
                        }
                }

                if let currentPhoto, currentPhoto.isVideo, !isPlayingVideo {
                    if isLoadingVideo {
                        ProgressView()
                            .progressViewStyle(.circular)
                            .tint(.white)
                            .scaleEffect(1.5)
                    } else {
                        Button(action: {
                            Task {
                                await playVideo(for: currentPhoto)
                            }
                        }) {
                            Image(systemName: "play.circle.fill")
                                .font(.system(size: 72))
                                .foregroundColor(.white)
                                .shadow(color: .black.opacity(0.4), radius: 6, x: 0, y: 3)
                        }
                    }
                }

                if !isPlayingVideo && isLoadingFullImage && !canShareFullImage {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .tint(.white)
                } else if !isPlayingVideo && displayImage == nil && fullImageLoadFailed {
                    VStack(spacing: 8) {
                        Image(systemName: "exclamationmark.icloud")
                            .font(.largeTitle)
                            .foregroundColor(.white.opacity(0.75))
                        Text("Unable to load full photo")
                            .font(.subheadline)
                            .foregroundColor(.white.opacity(0.75))
                    }
                }
            }
            .padding(.bottom, 100)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) {
            if let currentPhoto {
                TimelinePhotoCarousel(
                    photos: photos,
                    selectedPhotoID: currentPhoto.id,
                    photoStore: photoStore,
                    onSelectPhoto: { photo in
                        selectedPhotoID = photo.id
                    }
                )
                .padding(.bottom, 8)
            }
        }
        .toolbar {
            if let leadingCloseTitle {
                ToolbarItem(placement: .topBarLeading) {
                    Button(leadingCloseTitle) {
                        onClose()
                    }
                }
            }

            ToolbarItemGroup(placement: .topBarTrailing) {
                Button(action: {
                    showingShareSheet = true
                }) {
                    Image(systemName: "square.and.arrow.up")
                }
                .disabled(!canShareFullImage)
                .accessibilityLabel("Share picture")

                if let trailingCloseTitle {
                    Button(trailingCloseTitle) {
                        onClose()
                    }
                }
            }
        }
        .task(id: "\(selectedPhotoID)-\(photoScenePhaseDescription(scenePhase))") {
            guard scenePhase == .active, let currentPhoto else { return }
            let photoID = currentPhoto.id

            if let cachedImage = photoStore.fullImage(for: currentPhoto) {
                loadedFullImagePhotoID = photoID
                fullImage = cachedImage
                isLoadingFullImage = false
                fullImageLoadFailed = false
                return
            }

            loadedFullImagePhotoID = photoID
            fullImage = nil
            isLoadingFullImage = true
            fullImageLoadFailed = false

            let loadedImage = await photoStore.loadFullImage(for: currentPhoto)
            guard !Task.isCancelled, selectedPhotoID == photoID else { return }

            loadedFullImagePhotoID = photoID
            fullImage = loadedImage
            isLoadingFullImage = false
            fullImageLoadFailed = (loadedImage == nil)
        }
        .onChange(of: scenePhase) { oldPhase, newPhase in
            photoStore.setSceneSuspended(newPhase != .active, reason: "TimelinePhotoDetailView scene phase \(photoScenePhaseDescription(oldPhase)) -> \(photoScenePhaseDescription(newPhase))")
            if newPhase != .active {
                player?.pause()
            }
        }
        .sheet(isPresented: $showingShareSheet) {
            if let currentPhoto,
               let image = (loadedFullImagePhotoID == currentPhoto.id ? fullImage : nil) ?? photoStore.fullImage(for: currentPhoto) {
                TimelinePhotoActivityView(items: [image])
            }
        }
        .onChange(of: selectedPhotoID) { _, _ in
            player?.seek(to: .zero)
            player?.pause()
            player = nil
            withAnimation(.easeInOut(duration: 0.25)) {
                isPlayingVideo = false
            }
            isLoadingVideo = false
        }
        .onDisappear {
            player?.pause()
            player = nil
            withAnimation(.easeInOut(duration: 0.25)) {
                isPlayingVideo = false
            }
            isLoadingVideo = false
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { notification in
            if let item = notification.object as? AVPlayerItem, item == player?.currentItem {
                player?.seek(to: .zero)
                player?.pause()
                withAnimation(.easeInOut(duration: 0.25)) {
                    isPlayingVideo = false
                }
            }
        }
    }

    private func playVideo(for photo: TimelinePhoto) async {
        guard scenePhase == .active, !isLoadingVideo else { return }
        let photoID = photo.id
        isLoadingVideo = true
        defer {
            if selectedPhotoID == photoID {
                isLoadingVideo = false
            }
        }
        if let playerItem = await photoStore.loadVideoAsset(for: photo) {
            guard selectedPhotoID == photoID, scenePhase == .active else { return }
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try? AVAudioSession.sharedInstance().setActive(true)
            let newPlayer = AVPlayer(playerItem: playerItem)
            self.player = newPlayer
            withAnimation(.easeInOut(duration: 0.25)) {
                self.isPlayingVideo = true
            }
        }
    }

    private func showPreviousPhoto() {
        guard let currentPhotoIndex, currentPhotoIndex > 0 else { return }
        selectedPhotoID = photos[currentPhotoIndex - 1].id
    }

    private func showNextPhoto() {
        guard let currentPhotoIndex, currentPhotoIndex < photos.index(before: photos.endIndex) else { return }
        selectedPhotoID = photos[currentPhotoIndex + 1].id
    }
}

struct TimelinePhotoCarousel: View {
    let photos: [TimelinePhoto]
    let selectedPhotoID: String
    @ObservedObject var photoStore: TimelinePhotoStore
    let onSelectPhoto: (TimelinePhoto) -> Void

    private let thumbnailSize: CGFloat = 62
    private let thumbnailSpacing: CGFloat = 10
    private let topPadding: CGFloat = 10
    private let bottomPadding: CGFloat = 12
    private let horizontalPadding: CGFloat = 14

    private var carouselHeight: CGFloat {
        thumbnailSize + topPadding + bottomPadding
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: thumbnailSpacing) {
                    ForEach(photos) { photo in
                        let isSelected = photo.id == selectedPhotoID

                        Button(action: {
                            onSelectPhoto(photo)
                        }) {
                            TimelineSquarePhoto(photo: photo, photoStore: photoStore, size: thumbnailSize)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .stroke(isSelected ? Color.white : Color.white.opacity(0.18), lineWidth: isSelected ? 2 : 1)
                                )
                                .opacity(isSelected ? 1 : 0.76)
                        }
                        .buttonStyle(.plain)
                        .id(photo.id)
                        .accessibilityLabel("Show picture")
                    }
                }
                .padding(.horizontal, horizontalPadding)
                .padding(.top, topPadding)
                .padding(.bottom, bottomPadding)
            }
            .frame(height: carouselHeight, alignment: .bottom)
            .background(
                Color.black.opacity(0.82)
                    .overlay(alignment: .top) {
                        Rectangle()
                            .fill(Color.white.opacity(0.12))
                            .frame(height: 0.5)
                    }
            )
            .onAppear {
                proxy.scrollTo(selectedPhotoID, anchor: .center)
            }
            .onChange(of: selectedPhotoID) { _, newValue in
                withAnimation(.easeInOut(duration: 0.2)) {
                    proxy.scrollTo(newValue, anchor: .center)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: carouselHeight, alignment: .bottom)
    }
}

struct TimelineZoomableImageView: UIViewRepresentable {
    let image: UIImage
    let photoID: String
    let onDismissRequest: () -> Void
    let onShowPreviousPhoto: (() -> Void)?
    let onShowNextPhoto: (() -> Void)?

    func makeUIView(context: Context) -> ZoomableImageContainerView {
        let view = ZoomableImageContainerView()
        view.onDismissRequest = onDismissRequest
        view.onShowPreviousPhoto = onShowPreviousPhoto
        view.onShowNextPhoto = onShowNextPhoto
        return view
    }

    func updateUIView(_ uiView: ZoomableImageContainerView, context: Context) {
        uiView.onDismissRequest = onDismissRequest
        uiView.onShowPreviousPhoto = onShowPreviousPhoto
        uiView.onShowNextPhoto = onShowNextPhoto
        uiView.setImage(image, photoID: photoID)
    }
}

class ZoomableImageContainerView: UIView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    private let scrollView = UIScrollView()
    private let imageView = UIImageView()
    private var currentImage: UIImage?
    private var currentPhotoID: String?
    private var needsZoomReset = true
    private var lastBoundsSize: CGSize = .zero
    
    private let minimumPhotoZoomScale: CGFloat = 1
    private let defaultMaximumPhotoZoomScale: CGFloat = 8
    private let absoluteMaxPhotoZoomScale: CGFloat = 12
    private let minDoubleTapZoomScale: CGFloat = 3
    private let maxDoubleTapZoomScale: CGFloat = 3

    var onDismissRequest: (() -> Void)?
    var onShowPreviousPhoto: (() -> Void)?
    var onShowNextPhoto: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    func setImage(_ image: UIImage, photoID: String) {
        let isSamePhoto = (currentPhotoID == photoID)
        currentPhotoID = photoID
        if currentImage !== image {
            currentImage = image
            imageView.image = image
            if !isSamePhoto {
                needsZoomReset = true
            }
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        scrollView.frame = bounds

        if needsZoomReset || bounds.size != lastBoundsSize {
            resetZoom()
            needsZoomReset = false
            lastBoundsSize = bounds.size
        } else {
            centerImage()
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        imageView
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerImage()
    }

    private func configure() {
        backgroundColor = .black
        scrollView.backgroundColor = .black
        scrollView.delegate = self
        scrollView.bouncesZoom = true
        scrollView.showsHorizontalScrollIndicator = true
        scrollView.showsVerticalScrollIndicator = true
        scrollView.minimumZoomScale = minimumPhotoZoomScale
        scrollView.maximumZoomScale = defaultMaximumPhotoZoomScale

        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = true

        scrollView.addSubview(imageView)
        addSubview(scrollView)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)

        let swipeDown = UISwipeGestureRecognizer(target: self, action: #selector(handleDismissSwipe(_:)))
        swipeDown.direction = .down
        swipeDown.delegate = self
        scrollView.addGestureRecognizer(swipeDown)

        let swipeRight = UISwipeGestureRecognizer(target: self, action: #selector(handlePhotoSwipe(_:)))
        swipeRight.direction = .right
        swipeRight.delegate = self
        scrollView.addGestureRecognizer(swipeRight)

        let swipeLeft = UISwipeGestureRecognizer(target: self, action: #selector(handlePhotoSwipe(_:)))
        swipeLeft.direction = .left
        swipeLeft.delegate = self
        scrollView.addGestureRecognizer(swipeLeft)

        scrollView.panGestureRecognizer.require(toFail: swipeDown)
        scrollView.panGestureRecognizer.require(toFail: swipeRight)
        scrollView.panGestureRecognizer.require(toFail: swipeLeft)
    }

    private func resetZoom() {
        guard let image = currentImage, bounds.width > 0, bounds.height > 0 else { return }

        let imageSize = image.size
        guard imageSize.width > 0, imageSize.height > 0 else { return }

        let widthScale = bounds.width / imageSize.width
        let heightScale = bounds.height / imageSize.height
        let fitScale = min(widthScale, heightScale)
        let fittedSize = CGSize(width: imageSize.width * fitScale, height: imageSize.height * fitScale)
        let pixelScale = max(imageSize.width / max(fittedSize.width, 1), imageSize.height / max(fittedSize.height, 1))

        scrollView.minimumZoomScale = minimumPhotoZoomScale
        scrollView.maximumZoomScale = max(defaultMaximumPhotoZoomScale / 2, min(absoluteMaxPhotoZoomScale, pixelScale))
        scrollView.zoomScale = minimumPhotoZoomScale
        imageView.frame = CGRect(origin: .zero, size: fittedSize)
        scrollView.contentSize = fittedSize
        centerImage()
    }

    private func centerImage() {
        let boundsSize = scrollView.bounds.size
        var frame = imageView.frame
        frame.origin.x = max((boundsSize.width - frame.width) / 2, 0)
        frame.origin.y = max((boundsSize.height - frame.height) / 2, 0)
        imageView.frame = frame
    }

    @objc private func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
        if scrollView.zoomScale > scrollView.minimumZoomScale + 0.01 {
            scrollView.setZoomScale(scrollView.minimumZoomScale, animated: true)
            return
        }

        let targetScale = min(scrollView.maximumZoomScale, max(minDoubleTapZoomScale, scrollView.minimumZoomScale * maxDoubleTapZoomScale))
        let tapPoint = recognizer.location(in: imageView)
        let zoomSize = CGSize(
            width: scrollView.bounds.width / targetScale,
            height: scrollView.bounds.height / targetScale
        )
        let zoomOrigin = CGPoint(
            x: tapPoint.x - zoomSize.width / 2,
            y: tapPoint.y - zoomSize.height / 2
        )
        scrollView.zoom(to: CGRect(origin: zoomOrigin, size: zoomSize), animated: true)
    }

    @objc private func handleDismissSwipe(_ recognizer: UISwipeGestureRecognizer) {
        onDismissRequest?()
    }

    @objc private func handlePhotoSwipe(_ recognizer: UISwipeGestureRecognizer) {
        switch recognizer.direction {
        case .right:
            onShowPreviousPhoto?()
        case .left:
            onShowNextPhoto?()
        default:
            break
        }
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if let swipeGesture = gestureRecognizer as? UISwipeGestureRecognizer {
            guard scrollView.zoomScale <= scrollView.minimumZoomScale + 0.01 else { return false }

            switch swipeGesture.direction {
            case .down:
                return onDismissRequest != nil
            case .right:
                return onShowPreviousPhoto != nil
            case .left:
                return onShowNextPhoto != nil
            default:
                return true
            }
        }
        return true
    }
}

struct TimelinePhotoActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - Previews

#if DEBUG
#Preview("Square Photo") {
    let store = TimelinePhotoStore.preview
    let photo = TimelinePhoto(id: "dummy", pixelWidth: 100, pixelHeight: 100)
    TimelineSquarePhoto(photo: photo, photoStore: store, size: 56)
        .padding()
}

#Preview("Large Thumbnail") {
    let store = TimelinePhotoStore.preview
    let photo = TimelinePhoto(id: "dummy", pixelWidth: 150, pixelHeight: 100)
    TimelineLargePhotoThumbnail(photo: photo, photoStore: store, height: 100)
        .padding()
}

#Preview("Carousel") {
    let store = TimelinePhotoStore.preview
    let photo = TimelinePhoto(id: "dummy", pixelWidth: 100, pixelHeight: 100)
    TimelinePhotoCarousel(photos: [photo], selectedPhotoID: "dummy", photoStore: store, onSelectPhoto: { _ in })
}

#Preview("Detail View") {
    NavigationStack {
        let store = TimelinePhotoStore.preview
        let photo = TimelinePhoto(id: "dummy", pixelWidth: 100, pixelHeight: 100)
        TimelinePhotoDetailView(
            photos: [photo],
            initialPhotoID: "dummy",
            photoStore: store,
            onClose: {},
            leadingCloseTitle: "Back",
            trailingCloseTitle: "Done"
        )
    }
}

#Preview("Attachment View (Medium)") {
    let store = TimelinePhotoStore.preview
    TimelinePhotoAttachmentView(
        photoStore: store,
        cacheKey: "dummy_key",
        interval: DateInterval(start: Date(), duration: 60),
        displayMode: .medium,
        onOpenPhoto: { _ in }
    )
    .padding()
}

#Preview("Viewer") {
    let store = TimelinePhotoStore.preview
    let photo = TimelinePhoto(id: "dummy", pixelWidth: 100, pixelHeight: 100)
    TimelinePhotoViewer(photos: [photo], initialPhotoID: "dummy", photoStore: store)
}
#endif

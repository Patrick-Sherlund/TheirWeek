import Lottie
import SwiftUI

enum WelcomeArtwork {
    static let resource = "TheirWeekIllustratedAppCalendar"
    static let animationID = "TheirWeek — Illustrated family calendar"

    // Lottie reads the v2 manifest, animation and raster provider on its serial IO queue.
    // The archive belongs to this presentation, so it needn't outlive the player in a global cache.
    static func load() async throws -> DotLottieFile {
        try await DotLottieFile.named(resource, dotLottieCache: nil)
    }

    static var poster: UIImage? {
        guard let path = Bundle.main.path(forResource: "WelcomePoster", ofType: "png") else { return nil }
        return UIImage(contentsOfFile: path)
    }
}

struct WelcomeHero: UIViewRepresentable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase

    func makeUIView(context: Context) -> WelcomeHeroSurface { WelcomeHeroSurface() }

    func updateUIView(_ view: WelcomeHeroSurface, context: Context) {
        view.update(reduceMotion: reduceMotion, active: phase == .active)
    }

    static func dismantleUIView(_ view: WelcomeHeroSurface, coordinator: Void) {
        view.finish()
    }
}

@MainActor final class WelcomeHeroSurface: UIView {
    private let poster = UIImageView(image: WelcomeArtwork.poster)
    private(set) var loading: Task<Void, Never>?
    private var player: LottieAnimationView?
    private var active = false
    private var finished = false
    private var playing = false
    #if DEBUG && targetEnvironment(simulator)
    private let previewFrame = ProcessInfo.processInfo.environment["THEIRWEEK_WELCOME_FRAME"].flatMap(Double.init)
    #endif

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        poster.contentMode = .scaleAspectFit
        addSubview(poster)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        poster.frame = bounds
        player?.frame = bounds
    }

    func update(reduceMotion: Bool, active: Bool) {
        self.active = active
        guard !finished else { return }

        if reduceMotion {
            showPoster()
            return
        }

        if player != nil {
            updatePlayback()
        } else if loading == nil, active {
            loading = Task { [weak self] in
                do {
                    let file = try await WelcomeArtwork.load()
                    try Task.checkCancellation()
                    self?.install(file)
                } catch {
                    if !Task.isCancelled { self?.finish() }
                }
            }
        }
    }

    private func install(_ file: DotLottieFile) {
        loading = nil
        guard let composition = file.animations.first(where: { $0.configuration.id == WelcomeArtwork.animationID }),
              let imageProvider = composition.configuration.imageProvider else {
            finish()
            return
        }

        let images = WelcomeImageProvider(archive: imageProvider)
        let view = LottieAnimationView(
            animation: composition.animation,
            imageProvider: images,
            configuration: LottieConfiguration(renderingEngine: .mainThread)
        )
        guard !images.missingImage else {
            finish()
            return
        }

        view.contentMode = .scaleAspectFit
        view.isUserInteractionEnabled = false
        view.respectAnimationFrameRate = true
        view.animationSpeed = 1
        view.backgroundBehavior = .pause
        view.windowBackgroundBehavior = .pauseAndRestore
        view.frame = bounds
        player = view
        insertSubview(view, belowSubview: poster)
        view.layoutIfNeeded()
        view.currentFrame = composition.animation.startFrame
        #if DEBUG && targetEnvironment(simulator)
        if let previewFrame {
            view.currentFrame = min(max(previewFrame, composition.animation.startFrame), composition.animation.endFrame - 1)
        }
        #endif
        view.forceDisplayUpdate()
        poster.isHidden = true
        updatePlayback()
    }

    private func updatePlayback() {
        #if DEBUG && targetEnvironment(simulator)
        guard previewFrame == nil else { return }
        #endif
        guard !finished, let player, playing != active else { return }
        playing = active
        if active {
            // Lottie resumes at its paused frame and repeats this entire range on later cycles.
            player.play(fromProgress: 0, toProgress: 1, loopMode: .loop)
        } else {
            player.pause()
        }
    }

    func finish() {
        finished = true
        showPoster()
    }

    private func showPoster() {
        playing = false
        loading?.cancel()
        loading = nil
        poster.isHidden = false
        player?.pause()
        player?.removeFromSuperview()
        player = nil
    }
}

/// Lottie eagerly requests images while building its main-thread layer tree.
/// Keep the archive's own image lookup and detect an incomplete raster scene before revealing it.
private final class WelcomeImageProvider: AnimationImageProvider {
    let archive: AnimationImageProvider
    private(set) var missingImage = false

    init(archive: AnimationImageProvider) { self.archive = archive }

    func imageForAsset(asset: ImageAsset) -> CGImage? {
        let image = archive.imageForAsset(asset: asset)
        if image == nil { missingImage = true }
        return image
    }
}

import Lottie
import SwiftUI

/// Both appearances share one authored timeline, so changing direction during dusk
/// continues from the frame already on screen.
struct WoodlandOwl: UIViewRepresentable {
    let night: Bool
    let hue: Hue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase

    func makeCoordinator() -> Playback { Playback() }

    func makeUIView(context: Context) -> LottieAnimationView {
        let view = LottieAnimationView(animation: .named("WoodlandOwl"))
        view.contentMode = .scaleAspectFill
        view.clipsToBounds = true
        view.backgroundBehavior = .pause
        view.windowBackgroundBehavior = .pauseAndRestore
        view.isUserInteractionEnabled = false
        return view
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: LottieAnimationView, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height else { return nil }
        return CGSize(width: width, height: height)
    }

    func updateUIView(_ view: LottieAnimationView, context: Context) {
        context.coordinator.update(view, night: night, hue: hue, animate: !reduceMotion && phase == .active)
    }

    static func dismantleUIView(_ view: LottieAnimationView, coordinator: Playback) { view.stop() }

    @MainActor final class Playback {
        private var previousNight: Bool?
        private var previousHue: Hue?
        private var wasAnimating = false

        func update(_ view: LottieAnimationView, night: Bool, hue: Hue, animate: Bool) {
            let currentFrame = view.realtimeAnimationFrame
            let changedMode = previousNight != night
            if changedMode || previousHue != hue {
                let color = UIColor(hue.color(dark: night)).lottieColorValue
                view.setValueProvider(ColorValueProvider(color), keypath: AnimationKeypath(keypath: "Scarf.Silk.Dye.Color"))
                previousHue = hue
            }
            guard changedMode || wasAnimating != animate else { return }

            let isTransition = previousNight != nil && changedMode
            previousNight = night
            wasAnimating = animate
            guard let dusk = view.frameTime(forMarker: "Dusk"),
                  let moonrise = view.frameTime(forMarker: "Night") else { return }
            let restingFrame = night ? moonrise : dusk
            view.pause()
            guard animate else {
                view.currentFrame = restingFrame
                return
            }
            if isTransition {
                view.play(fromFrame: min(moonrise, max(dusk, currentFrame)), toFrame: restingFrame, loopMode: .playOnce) { [weak self, weak view] finished in
                    guard finished, let self, let view, self.previousNight == night, self.wasAnimating else { return }
                    self.playIdle(view, night: night)
                }
            } else {
                playIdle(view, night: night)
            }
        }

        private func playIdle(_ view: LottieAnimationView, night: Bool) {
            view.play(marker: night ? "Night" : "Day", loopMode: .loop)
        }
    }
}

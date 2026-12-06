import CryptoKit
import Foundation
import Lottie
import Testing
import UIKit
@testable import TheirWeek

struct WelcomeArtworkTests {
    @Test func productionArchiveProvidesTheAuthoredTimelineAndEveryRasterLayer() async throws {
        let url = try #require(Bundle.main.url(forResource: WelcomeArtwork.resource, withExtension: "lottie"))
        let bytes = try Data(contentsOf: url)
        #expect(bytes.count == 10_442_842)
        let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        #expect(hash == "ff6c1c3a10987680907d936ffc7d7c2c63ac6907af55e6a6b7b8bdd7eff33091")

        let file = try await WelcomeArtwork.load()
        #expect(file.animations.count == 1)
        let entry = try #require(file.animations.first)
        #expect(entry.configuration.id == WelcomeArtwork.animationID)
        #expect(entry.configuration.speed == 1)
        #expect(entry.configuration.loopMode == .playOnce)
        #expect(entry.animation.bounds.size == CGSize(width: 852, height: 704))
        #expect(entry.animation.startFrame == 0)
        #expect(entry.animation.endFrame == 1230)
        #expect(entry.animation.framerate == 30)
        #expect(entry.animation.duration == 41)
        #expect(entry.animation.markerNames == ["Green to blue handoff", "Blue house window play",
                                                "Blue to green handoff", "Sage house window play"])
        let poster = try #require(WelcomeArtwork.poster?.cgImage)
        #expect(poster.width == 852 && poster.height == 704)

        // Exercise the runtime's lookup using the relative filename AND the authored /i/ directory.
        let provider = try #require(entry.configuration.imageProvider)
        let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(entry.animation)) as? [String: Any])
        let assets = try #require(json["assets"] as? [[String: Any]])
        let rasters = assets.filter { $0["p"] is String }
        #expect(rasters.count == 543)
        for raster in rasters {
            let descriptor = try JSONDecoder().decode(ImageAsset.self, from: JSONSerialization.data(withJSONObject: raster))
            #expect(descriptor.directory == "/i/")
            let image = try #require(provider.imageForAsset(asset: descriptor), "Missing \(descriptor.name)")
            #expect(Double(image.width) == descriptor.width && Double(image.height) == descriptor.height)
        }
    }

    @MainActor @Test func foregroundResumesTheFullLoopAcrossRedrawsAndMotionChanges() async throws {
        let surface = WelcomeHeroSurface(frame: CGRect(x: 0, y: 0, width: 390, height: 322))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        window.rootViewController = controller
        controller.view.addSubview(surface)
        window.isHidden = false
        defer {
            surface.finish()
            window.isHidden = true
        }

        surface.update(reduceMotion: true, active: true)
        #expect(surface.loading == nil)
        surface.update(reduceMotion: false, active: true)
        let loading = try #require(surface.loading)
        surface.update(reduceMotion: false, active: true)
        await loading.value
        let player = try #require(surface.subviews.compactMap { $0 as? LottieAnimationView }.first)
        let fullLoop = LottiePlaybackMode.playing(.fromProgress(0, toProgress: 1, loopMode: .loop))
        #expect(player.currentPlaybackMode == fullLoop)
        #expect(player.animationSpeed == 1)
        surface.update(reduceMotion: false, active: false)
        player.currentFrame = 1200
        surface.update(reduceMotion: false, active: false)
        #expect(player.currentFrame == 1200)
        surface.update(reduceMotion: false, active: true)
        // Observe the end of this resumed pass and motion in the next through the real player.
        let deadline = ContinuousClock.now + .seconds(5)
        var sawClosingFrames = false
        var advancedInNextLoop = false
        while ContinuousClock.now < deadline {
            surface.update(reduceMotion: false, active: true)
            let frame = player.realtimeAnimationFrame
            if frame > 1200 { sawClosingFrames = true }
            if sawClosingFrames && (2..<200).contains(frame) {
                advancedInNextLoop = true
                break
            }
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(advancedInNextLoop)
        #expect(player.currentPlaybackMode == fullLoop)
        #expect(surface.subviews.first === player)
        #expect(surface.loading == nil)

        surface.update(reduceMotion: true, active: true)
        #expect(surface.loading == nil)
        #expect(surface.subviews.count == 1)
        #expect(surface.subviews.first is UIImageView)
        #expect(surface.subviews.first?.isHidden == false)
        surface.update(reduceMotion: false, active: true)
        let resumedLoading = try #require(surface.loading)
        await resumedLoading.value
        #expect(surface.subviews.compactMap { $0 as? LottieAnimationView }.first?.currentPlaybackMode == fullLoop)

        surface.finish()
        surface.update(reduceMotion: false, active: true)
        #expect(surface.loading == nil)
        #expect(surface.subviews.count == 1)
    }
}

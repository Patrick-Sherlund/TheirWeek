import Lottie
import SwiftUI

struct CalendarHeaderArt: View {
    let animate: Bool
    let didSettle: () -> Void

    var body: some View {
        ChildSetupCalendarArt(compact: true)
            .overlay {
                if animate {
                    LottieView(animation: .named("CalendarCornerLift"))
                        .resizable()
                        .playing()
                        .backgroundBehavior(.forceFinish)
                        .windowBackgroundBehavior(.forceFinish)
                        .animationDidFinish { finished in
                            if finished { didSettle() }
                        }
                }
            }
            .frame(width: 40, height: 40)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }
}

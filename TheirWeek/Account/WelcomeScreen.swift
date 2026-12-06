import SwiftUI

struct WelcomeScreen: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize = 44.5
    @ScaledMetric(relativeTo: .body) private var subtitleSize = 19.15
    @State private var signIn = AccountSignIn()

    // Median edge colors of the registered frame, continued into the paper around it.
    private let topPaper = Color(red: 253/255, green: 246/255, blue: 241/255)
    private let bottomPaper = Color(red: 253/255, green: 247/255, blue: 242/255)
    private let paper = Color(red: 253/255, green: 247/255, blue: 243/255)

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let scale = min(width / 390, 1.15)
            let heroHeight = width * 704 / 852
            let height = geometry.size.height + geometry.safeAreaInsets.top + geometry.safeAreaInsets.bottom
            let shortfall = max(0, 845 * scale - height)
            let gapScale = max(0.15, 1 - shortfall / 115)
            let topGap = max(0, width * 164 / 852 - geometry.safeAreaInsets.top) * gapScale
            ScrollView {
                VStack(spacing: 0) {
                    WelcomeHero()
                        .frame(width: width, height: heroHeight)
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                        .padding(.top, topGap)
                        .background(topPaper)

                    VStack(alignment: .leading, spacing: 0) {
                        VStack(alignment: .leading, spacing: typeSize.isAccessibilitySize ? 0 : -8 * scale) {
                            Text("Welcome to")
                            Text("TheirWeek")
                        }
                        .font(.system(size: titleSize * scale, weight: .bold))
                        .foregroundStyle(.black)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Welcome to TheirWeek")
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("welcome-heading")
                        Text("A shared calendar for co-parents.")
                            .font(.system(size: subtitleSize * scale))
                            .foregroundStyle(Color(white: 0.18))
                            .padding(.top, 6 * scale * gapScale)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 22 * scale)
                    .padding(.top, 13.5 * scale * gapScale)
                    .background(LinearGradient(colors: [bottomPaper, paper], startPoint: .top, endPoint: .bottom))

                    VStack(spacing: 0) {
                        AccountSignInStatus(signIn: signIn, reservesSpace: true)
                            .frame(minHeight: 46 * scale * gapScale)
                        AccountSignInControls(signIn: signIn, designScale: scale)
                    }
                    .padding(.horizontal, 16 * scale)
                    .padding(.bottom, 12)
                }
                .background(paper)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(paper)
            .background(alignment: .top) { topPaper.ignoresSafeArea(edges: .top) }
        }
        .background(paper.ignoresSafeArea())
        .environment(\.colorScheme, .light)
        .onChange(of: store.pendingCode) { _, code in
            if !code.isEmpty { signIn.cancel() }
        }
        .onDisappear { signIn.cancel() }
    }
}

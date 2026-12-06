import AuthenticationServices
import SwiftUI

struct AccountSignInStatus: View {
    @Environment(\.colorScheme) private var scheme
    let signIn: AccountSignIn
    var reservesSpace = false

    private var message: String? { signIn.isBusy ? "Signing in…" : signIn.errorMessage }
    private var ink: Color {
        if scheme == .dark { return .primary }
        return signIn.isBusy
            ? Color(red: 88/255, green: 84/255, blue: 90/255)
            : Color(red: 138/255, green: 53/255, blue: 68/255)
    }

    var body: some View {
        ZStack {
            if reservesSpace {
                // Keep room for a wrapped retry message at larger text sizes.
                Text("Sign-in didn’t finish. Try again.").hidden().accessibilityHidden(true)
            }
            if let message {
                HStack(spacing: 8) {
                    if signIn.isBusy { ProgressView().accessibilityHidden(true) }
                    Text(message)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("account-sign-in-status")
            }
        }
        .font(.callout)
        .foregroundStyle(ink)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: message) { _, message in
            if let message { AccessibilityNotification.Announcement(message).post() }
        }
    }
}

struct AccountSignInControls: View {
    @Environment(AppStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    @ScaledMetric(relativeTo: .body) private var controlHeight = 56.0
    let signIn: AccountSignIn
    var designScale: CGFloat = 1

    var body: some View {
        VStack(spacing: 12 * designScale) {
            AppleAccountButton(style: scheme == .dark ? .white : .black, radius: 12 * designScale,
                               signIn: signIn, store: store)
                .id(scheme)
                .frame(maxWidth: .infinity)
                .frame(height: controlHeight * designScale)
            Button { signIn.startGoogle(in: store) } label: {
                HStack(spacing: 12 * designScale) {
                    Image("GoogleSignInMark")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 28 * designScale, height: 28 * designScale)
                        .accessibilityHidden(true)
                    Text("Continue with Google")
                        .font(.custom("GoogleSans-Medium", size: 19 * designScale, relativeTo: .body))
                        .multilineTextAlignment(.center)
                }
                .foregroundStyle(Color(white: 31/255))
                .padding(.horizontal, 16 * designScale)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, minHeight: controlHeight * designScale)
                .background(.white, in: .rect(cornerRadius: 12 * designScale))
                .overlay {
                    RoundedRectangle(cornerRadius: 12 * designScale)
                        .strokeBorder(Color(red: 116/255, green: 119/255, blue: 117/255), lineWidth: 1)
                }
                .contentShape(.rect(cornerRadius: 12 * designScale))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("account-google")
        }
        .disabled(signIn.isBusy)
    }
}

// The system Continue control starts authorization after the provider's prerequisites are checked.
private struct AppleAccountButton: UIViewRepresentable {
    let style: ASAuthorizationAppleIDButton.Style
    let radius: CGFloat
    let signIn: AccountSignIn
    let store: AppStore

    func makeUIView(context: Context) -> ASAuthorizationAppleIDButton {
        let button = ASAuthorizationAppleIDButton(type: .continue, style: style)
        button.accessibilityIdentifier = "account-apple"
        button.addAction(UIAction { [weak button] _ in
            signIn.startApple(in: store, window: button?.window)
        }, for: .touchUpInside)
        return button
    }

    func updateUIView(_ button: ASAuthorizationAppleIDButton, context: Context) {
        button.cornerRadius = radius
        button.isEnabled = context.environment.isEnabled
    }
}

struct ContextualAccountSignIn: View {
    @State private var signIn = AccountSignIn()

    var body: some View {
        VStack(spacing: 8) {
            AccountSignInStatus(signIn: signIn)
            AccountSignInControls(signIn: signIn)
        }
        .onDisappear { signIn.cancel() }
    }
}

import SwiftUI

private let brandBlue = Color(red: 0, green: 163/255, blue: 233/255)
private let brandNavy = Color(red: 3/255, green: 47/255, blue: 96/255)

private extension View {
    func inter(_ weight: String, _ size: CGFloat) -> some View { font(.custom("Inter18pt-\(weight)", size: size)) }
}

/// A full-width sign-in button: icon on the left, text in the middle.
private struct LoginButton<Icon: View>: View {
    var title: String
    var background: Color
    var foreground: Color
    var stroke: Color = .clear
    @ViewBuilder var icon: () -> Icon
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Text(title).inter("SemiBold", 16).foregroundColor(foreground)
                HStack { icon().frame(width: 20, height: 20); Spacer() }.padding(.leading, 20)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 56)
            .background(RoundedRectangle(cornerRadius: 16).fill(background))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(stroke, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

/// A chat bubble with one tight corner.
private struct Bubble: Shape {
    var mine: Bool
    func path(in r: CGRect) -> Path {
        Path(UIBezierPath(roundedRect: r, byRoundingCorners: [.topLeft, .topRight, mine ? .bottomLeft : .bottomRight],
                          cornerRadii: CGSize(width: 18, height: 18)).cgPath)
    }
}

/// The sign-in screen: Google, Apple, or a phone number.
struct OnboardingView: View {
    @Environment(\.colorScheme) private var scheme
    @StateObject private var auth = SocialAuth()
    @State private var usePhone = false
    @State private var goVerify = false
    @State private var goHome = false

    var body: some View {
        VStack(spacing: 0) {
            hero
            panel
        }
        .background(Color("BackgroundColor").ignoresSafeArea())
        .navigationBarHidden(true)
        .background(NavigationGestureEnabler())
        .navigationDestination(isPresented: $usePhone) { whatsYourNumber() }
        .navigationDestination(isPresented: $goVerify) { VerifyNumberPromptView() }
        .navigationDestination(isPresented: $goHome) { LockScreen2View() }
        .onChange(of: auth.next) { n in
            switch n {
            case .verifyNumber: goVerify = true
            case .home: goHome = true
            case nil: break
            }
        }
    }

    private var hero: some View {
        GeometryReader { g in
            VStack(spacing: 0) {
                Image("ec_modern").resizable().scaledToFit().frame(width: 48, height: 48)
                    .frame(width: 84, height: 84)
                    .background(RoundedRectangle(cornerRadius: 28).fill(.white))
                    .environment(\.colorScheme, .light)
                    .accessibilityHidden(true)
                Text("Your message will become\nmore valuable here.")
                    .inter("SemiBold", 23).foregroundColor(.white).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 22)
                if g.size.height > 330 {   // short screens have no room for the bubbles
                    VStack(spacing: 10) {
                        HStack {
                            Text("Personal & Professional").inter("Medium", 14).foregroundColor(.white)
                                .padding(.horizontal, 16).padding(.vertical, 10)
                                .background(Bubble(mine: false).fill(.white.opacity(0.15)))
                            Spacer()
                        }
                        HStack {
                            Spacer()
                            Text("Valuable for Billion People").inter("SemiBold", 14).foregroundColor(brandNavy)
                                .padding(.horizontal, 16).padding(.vertical, 10)
                                .background(Bubble(mine: true).fill(.white))
                        }
                    }
                    .padding(.top, 28)
                }
            }
            .padding(.horizontal, 28)
            .frame(width: g.size.width, height: g.size.height)
        }
        .background(
            ZStack {
                LinearGradient(colors: [brandBlue, Color(red: 10/255, green: 108/255, blue: 176/255), brandNavy],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                GeometryReader { g in
                    Circle().fill(.white.opacity(0.08)).frame(width: 260, height: 260).position(x: g.size.width - 10, y: 50)
                    Circle().fill(.white.opacity(0.08)).frame(width: 180, height: 180).position(x: 10, y: g.size.height - 20)
                }
            }
            .mask(HeroShape())
            .ignoresSafeArea(edges: .top)
        )
    }

    private var panel: some View {
        VStack(spacing: 0) {
            Text("Welcome to Enclosure").inter("SemiBold", 24).foregroundColor(Color("TextColor"))
            Text("Sign in or create your account").inter("Regular", 15).foregroundColor(.gray).padding(.top, 6)

            LoginButton(title: "Continue with Google",
                        background: scheme == .dark ? Color(red: 27/255, green: 28/255, blue: 31/255) : .white,
                        foreground: Color("TextColor"),
                        stroke: scheme == .dark ? Color(white: 0.22) : Color(red: 217/255, green: 222/255, blue: 235/255),
                        icon: { Image("google_g").resizable().scaledToFit() }) { auth.google() }
                .padding(.top, 22)
            LoginButton(title: "Continue with Apple",
                        background: scheme == .dark ? .white : .black,
                        foreground: scheme == .dark ? .black : .white,
                        icon: { Image(systemName: "applelogo").font(.system(size: 20)).foregroundColor(scheme == .dark ? .black : .white) }) { auth.apple() }
                .padding(.top, 12)
            Button {
                SocialAuth.isLinking = false
                usePhone = true
            } label: {
                Text("Use phone number instead").inter("Medium", 15).foregroundColor(Color("TextColor"))
                    .frame(maxWidth: .infinity).frame(height: 48).contentShape(Rectangle())
            }
            .padding(.top, 6)

            Text(.init("By continuing you agree to our [Terms](https://enclosuremessenger.com/terms_and_conditions) and [Privacy Policy](https://enclosuremessenger.com/\(scheme == .dark ? "black_policy" : "white_policy"))."))
                .inter("Regular", 12).foregroundColor(.gray).tint(brandBlue).multilineTextAlignment(.center)
                .padding(.top, 4)
        }
        .disabled(auth.busy)
        .opacity(auth.busy ? 0.5 : 1)
        .overlay { if auth.busy { ProgressView() } }
        .padding(.horizontal, 24)
        .padding(.top, 26)
        .padding(.bottom, 12)
    }
}

/// A rectangle with rounded bottom corners.
private struct HeroShape: Shape {
    func path(in r: CGRect) -> Path {
        Path(UIBezierPath(roundedRect: r, byRoundingCorners: [.bottomLeft, .bottomRight],
                          cornerRadii: CGSize(width: 36, height: 36)).cgPath)
    }
}

/// After a Google/Apple sign-in (and from Settings): verify a phone number, or skip.
struct VerifyNumberPromptView: View {
    var fromSettings = false
    @Environment(\.dismiss) private var dismiss
    @State private var verify = false
    @State private var goHome = false

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { g in
                ScrollView {
                    VStack(spacing: 0) {
                        Image(systemName: "person.2.fill").font(.system(size: 40)).foregroundColor(brandBlue)
                            .frame(width: 104, height: 104)
                            .background(Circle().fill(brandBlue.opacity(0.12)))
                        Text("Find your friends").inter("SemiBold", 28).foregroundColor(Color("TextColor")).padding(.top, 26)
                        Text("Verify your phone number to find people you know on Enclosure.")
                            .inter("Regular", 15).foregroundColor(.gray).multilineTextAlignment(.center)
                            .padding(.top, 8).padding(.bottom, 14)
                        row("person.2.fill", "Friends from your contacts", "See who is already on Enclosure")
                        row("iphone", "Just one code, one time", "No code when you sign in again")
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, minHeight: g.size.height)
                }
            }
            LoginButton(title: "Verify number", background: brandNavy, foreground: .white,
                        icon: { Image(systemName: "iphone").foregroundColor(.white) }) {
                SocialAuth.isLinking = true
                verify = true
            }
            .padding(.horizontal, 24)
            Button {
                SocialAuth.isLinking = false
                if fromSettings { dismiss() } else { goHome = true }
            } label: {
                Text("Not now").inter("Medium", 15).foregroundColor(Color("TextColor"))
                    .frame(maxWidth: .infinity).frame(height: 48).contentShape(Rectangle())
            }
            .padding(.horizontal, 24).padding(.top, 6).padding(.bottom, 12)
        }
        .background(Color("BackgroundColor").ignoresSafeArea())
        .navigationBarHidden(true)
        .navigationDestination(isPresented: $verify) { whatsYourNumber() }
        .navigationDestination(isPresented: $goHome) { LockScreen2View() }
    }

    private func row(_ icon: String, _ title: String, _ sub: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.system(size: 18)).foregroundColor(brandBlue)
                .frame(width: 44, height: 44).background(Circle().fill(brandBlue.opacity(0.12)))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).inter("SemiBold", 15).foregroundColor(Color("TextColor"))
                Text(sub).inter("Regular", 13).foregroundColor(.gray)
            }
            Spacer()
        }
        .padding(.top, 18)
    }
}

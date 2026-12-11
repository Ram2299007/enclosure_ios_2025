//
//  ContentView.swift
//  Enclosure
//
//  Created by Ram Lohar on 14/03/25.


import SwiftUI

struct ContentView: View {
    @State var isNavigating = false
    @State var isNavigatingToMain = false
    @State var isNavigatingToOnboarding = false
    @State private var logoImageName: String = {
        let themeColor = UserDefaults.standard.string(forKey: Constant.ThemeColorKey) ?? "#00A3E9"
        switch themeColor {
        case "#ff0080": return "pinklogopng"
        case "#00A3E9": return "ec_modern"
        case "#7adf2a": return "popatilogopng"
        case "#ec0001": return "redlogopng"
        case "#16f3ff": return "bluelogopng"
        case "#FF8A00": return "orangelogopng"
        case "#7F7F7F": return "graylogopng"
        case "#D9B845": return "yellowlogopng"
        case "#346667": return "greenlogoppng"
        case "#9846D9": return "voiletlogopng"
        case "#A81010": return "red2logopng"
        default: return "ec_modern"
        }
    }()

    // Helper function to hide keyboard
    private func hideKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
    
    var body: some View {
        ZStack {
            NavigationStack {
                ZStack {
                    Color("BackgroundColor")
                        .edgesIgnoringSafeArea(.all)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            hideKeyboard()
                        }
                    
                    // Same places as the Launch Screen, so nothing moves when it hands over: the logo in the middle of
                    // the whole screen, "from Rollspell" (like WhatsApp's "from Meta") 24 pt above the bottom safe area.
                    Image(logoImageName)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 110, height: 110)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .ignoresSafeArea()
                    // Hidden for now, to come later: set showsSplashBrand = true and un-hide it in Launch Screen.storyboard
                    if Self.showsSplashBrand {
                    VStack {
                        Spacer()
                        Image("splash_branding")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 200, height: 80)
                            .padding(.bottom, 24)
                    }
                    }
                }
                .navigationDestination(isPresented: $isNavigating) {
                    LockScreen2View()
                }
                .navigationDestination(isPresented: $isNavigatingToOnboarding) {
                    OnboardingView()
                }
                .onAppear {
                    print("🔍 [ContentView] onAppear called")
                    setupSplashScreen()
                    startSplashThread()
                    
                    // Check for shared content from Share Extension when app opens
                    checkForSharedContentOnLaunch()
                }
                .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("ThemeColorUpdated"))) { notification in
                    setupSplashScreen()
                }
                .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("HandleSharedContent"))) { notification in
                    print("📤 [ContentView] Received HandleSharedContent notification")
                    // Ensure we navigate to MainActivityOld if not already there
                    let uid = UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? "0"
                    if uid != "0" {
                        let sleepKeyCheckOFF = UserDefaults.standard.string(forKey: Constant.sleepKeyCheckOFF) ?? ""
                        let loggedInKey = UserDefaults.standard.string(forKey: Constant.loggedInKey) ?? ""
                        if loggedInKey == Constant.loggedInKey && sleepKeyCheckOFF != "on" {
                            isNavigatingToMain = true
                        }
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("ForceLogout"))) { _ in
                    print("🔐 [ContentView] ForceLogout received - navigating to onboarding")
                    isNavigatingToMain = false
                    isNavigating = false
                    isNavigatingToOnboarding = true
                }
            }
            
            // Show MainActivityOld directly with smooth fade-in transition
            if isNavigatingToMain {
                MainActivityOld()
                    .transition(.opacity)
                    .zIndex(1)
                    .animation(.easeInOut(duration: 0.3), value: isNavigatingToMain)
            }
        }
    }
    
    /// "from Rollspell.com" under the logo (like WhatsApp's "from Meta"): off for now.
    static let showsSplashBrand = false

    // Setup splash screen logo based on theme color (matching Android and MainActivityOld)
    private func setupSplashScreen() {
        let themeColor = Constant.themeColor
        logoImageName = getLogoImage(for: themeColor)
        print("🎨 [ContentView] Splash screen logo set to: \(logoImageName) (theme: \(themeColor))")
    }
    
    // Get logo image name based on theme color (matching MainActivityOld logic)
    private func getLogoImage(for themeColor: String) -> String {
        switch themeColor {
        case "#ff0080":
            return "pinklogopng"
        case "#00A3E9":
            return "ec_modern"
        case "#7adf2a":
            return "popatilogopng"
        case "#ec0001":
            return "redlogopng"
        case "#16f3ff":
            return "bluelogopng"
        case "#FF8A00":
            return "orangelogopng"
        case "#7F7F7F":
            return "graylogopng"
        case "#D9B845":
            return "yellowlogopng"
        case "#346667":
            return "greenlogoppng"
        case "#9846D9":
            return "voiletlogopng"
        case "#A81010":
            return "red2logopng"
        default:
            return "ec_modern"
        }
    }
    
    // Start splash thread with 0 delay
    private func startSplashThread() {
        print("🔍 [ContentView] startSplashThread() called - showing themed splash for 1.5s")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            print("🔍 [ContentView] Navigation triggered")
            navigateToNextScreen()
        }
    }
    
    // Navigate based on UID (matching Android logic)
    private func navigateToNextScreen() {
        let uid = UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? "0"
        
        print("🔍 [ContentView] navigateToNextScreen() called")
        print("🔍 [ContentView] UID: \(uid)")
        
        if uid == "0" {
            // No UID - go to onboarding screen (SplashScreen2 equivalent)
            print("🔍 [ContentView] UID is '0' - Navigating to OnboardingView")
            isNavigatingToOnboarding = true
        } else {
            // Has UID - check if lock screen is set up
            let sleepKeyCheckOFF = UserDefaults.standard.string(forKey: Constant.sleepKeyCheckOFF) ?? ""
            let loggedInKey = UserDefaults.standard.string(forKey: Constant.loggedInKey) ?? ""
            
            print("🔍 [ContentView] sleepKeyCheckOFF: '\(sleepKeyCheckOFF)'")
            print("🔍 [ContentView] loggedInKey: '\(loggedInKey)'")
            print("🔍 [ContentView] Constant.loggedInKey: '\(Constant.loggedInKey)'")
            
            if loggedInKey == Constant.loggedInKey {
                if sleepKeyCheckOFF == "on" {
                    // Sleep lock is enabled - show the lock screen so user must unlock
                    print("🔍 [ContentView] sleepKeyCheckOFF is 'on' - Navigating to LockScreen2View")
                    isNavigating = true
                } else {
                    // No lock active - go directly to main app
                    print("🔍 [ContentView] sleepKeyCheckOFF is not 'on' - Navigating to MainActivityOld")
                    isNavigatingToMain = true
                }
            } else {
                // User has UID but hasn't completed registration - go to onboarding
                print("🔍 [ContentView] loggedInKey does NOT match - Navigating to OnboardingView")
                isNavigatingToOnboarding = true
            }
        }
        
        print("🔍 [ContentView] Final navigation state - isNavigating: \(isNavigating), isNavigatingToMain: \(isNavigatingToMain), isNavigatingToOnboarding: \(isNavigatingToOnboarding)")
    }
    
    // Check for shared content when app launches (from Share Extension)
    private func checkForSharedContentOnLaunch() {
        // Add delay to ensure Share Extension has finished saving to UserDefaults
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            let sharedDefaults = UserDefaults(suiteName: "group.com.enclosure.data")
            
            if let contentType = sharedDefaults?.string(forKey: "sharedContentType") {
                print("📤 [ContentView] Found shared content on launch: \(contentType)")
                // Post notification so MainActivityOld can handle it
                NotificationCenter.default.post(name: NSNotification.Name("HandleSharedContent"), object: nil)
            } else {
                print("📤 [ContentView] No shared content found on launch")
            }
        }
    }
}

// OnboardingView (the sign-in screen) is in OnboardingView.swift

#Preview {
    ContentView().environment(\.managedObjectContext, PersistenceController.preview.container.viewContext)
}

import SwiftUI
import UIKit

struct WhatsYourNameDialog: View {
    @Binding var isPresented: Bool
    /// The name the account already has (Sign in with Apple / Google): then only age and gender are asked,
    /// never the name again (App Review 4.0).
    var knownName: String = ""
    @State private var name: String = ""
    @State private var showError: Bool = false
    @State private var isLoading: Bool = false
    @FocusState private var isNameFocused: Bool
    // Age (1...120) and gender ("male" | "female"), sent with create_name.
    @State private var age: String = ""
    @State private var gender: String = ""   // "" until the user taps Male or Female
    @State private var showAgeError: Bool = false
    @FocusState private var isAgeFocused: Bool
    
    var body: some View {
        ZStack {
            // Blurred background
            Color.black.opacity(0.0)
                .background(.ultraThinMaterial)
                .ignoresSafeArea()
                .onTapGesture {
                    // Dialog is not dismissible by tapping outside (matching Android)
                }
            
            // Centered dialog content
            VStack {
                Spacer()
                
                // Dialog box
                VStack(alignment: .leading, spacing: 0) {
                    // Title
                    Text(knownName.isEmpty ? "What's your\nname?" : "About\nyou")
                        .font(.custom("Inter18pt-SemiBold", size: 35))
                        .foregroundColor(Color("TextColor"))
                        .lineSpacing(25) // lineHeight 60dp (35sp + 25sp spacing)
                        .padding(.leading, 14)
                        .padding(.top, 9)
                    
                    // Subtitle
                    Text(knownName.isEmpty ? "Enter your name here" : "Enter your age and gender")
                        .font(.custom("Inter18pt-Regular", size: 16))
                        .foregroundColor(Color(UIColor(red: 0.62, green: 0.65, blue: 0.73, alpha: 1.0))) // #9EA6B9
                        .lineSpacing(8) // lineHeight 24dp (16sp + 8sp spacing)
                        .padding(.leading, 14)
                        .padding(.top, 2)
                    
                    // TextField (not shown when the account already has a name)
                    if knownName.isEmpty {
                    ZStack(alignment: .leading) {
                        // Background and border
                        RoundedRectangle(cornerRadius: 15)
                            .stroke(showError ? Color.red : (isNameFocused ? Color("TextColor") : Color("gray3")), lineWidth: 1.5)
                            .frame(height: 55)
                        
                        // Placeholder text (only when empty)
                        if name.isEmpty {
                            HStack {
                                Text("Name")
                                    .font(.custom("Inter18pt-Regular", size: 16))
                                    .foregroundColor(Color("gray3"))
                                    .padding(.leading, 29)
                                Spacer()
                            }
                            .allowsHitTesting(false)
                        }
                        
                        // Error icon (only when error)
                        if showError {
                            HStack {
                                Spacer()
                                Image(systemName: "nosign")
                                    .foregroundColor(.red)
                                    .font(.system(size: 20))
                                    .padding(.trailing, 29)
                            }
                            .allowsHitTesting(false)
                        }
                        
                        // Actual TextField
                        TextField("", text: $name)
                            .font(.custom("Inter18pt-Regular", size: 16))
                            .foregroundColor(Color("black_white_cross"))
                            .padding(.horizontal, 29)
                            .padding(.trailing, showError ? 50 : 29)
                            .focused($isNameFocused)
                            .onChange(of: name) { _ in
                                showError = false
                            }
                    }
                    .frame(height: 55)
                    .padding(.horizontal, 14)
                    .padding(.top, 23)
                    
                    // Error message
                    if showError {
                        Text("Missing name ?")
                            .font(.custom("Inter18pt-Regular", size: 14))
                            .foregroundColor(.red)
                            .padding(.leading, 14)
                            .padding(.top, 5)
                    }
                    }
                    
                    // Age: label left, number input right
                    HStack {
                        Text("Age")
                            .foregroundColor(Color("TextColor"))
                        Spacer()
                        TextField("0", text: $age)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .foregroundColor(Color("black_white_cross"))
                            .frame(width: 90)
                            .focused($isAgeFocused)
                            .onChange(of: age) { newValue in
                                showAgeError = false
                                let digits = String(newValue.filter { $0.isASCII && $0.isNumber }.prefix(3))
                                if digits != newValue { age = digits }
                            }
                    }
                    .font(.custom("Inter18pt-Regular", size: 16))
                    .padding(.horizontal, 16)
                    .frame(height: 55)
                    // a tap anywhere in the box (also on the "Age" label) opens the number field
                    .contentShape(Rectangle())
                    .onTapGesture { isAgeFocused = true }
                    .overlay(
                        RoundedRectangle(cornerRadius: 15)
                            .stroke(showAgeError ? Color.red : (isAgeFocused ? Color("TextColor") : Color("gray3")), lineWidth: 1.5)
                    )
                    .padding(.horizontal, 14)
                    .padding(.top, knownName.isEmpty ? 14 : 23)

                    if showAgeError {
                        Text("Enter a valid age (1-120)")
                            .font(.custom("Inter18pt-Regular", size: 14))
                            .foregroundColor(.red)
                            .padding(.leading, 14)
                            .padding(.top, 5)
                    }

                    // Gender: tap the Male or Female icon (no label)
                    HStack(spacing: 12) {
                        genderTile(value: "male", title: "Male", icon: "ic_male")
                        genderTile(value: "female", title: "Female", icon: "ic_female")
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 14)

                    // Submit Button
                    Button(action: {
                        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            showError = true
                        } else if WhatsYourNameDialog.parseAge(age) == nil {
                            showError = false
                            showAgeError = true
                            isAgeFocused = true
                        } else if gender.isEmpty {
                            showError = false
                            showAgeError = false
                            Constant.showToast(message: "Please select Male or Female")
                        } else {
                            showError = false
                            showAgeError = false
                            isLoading = true
                            submitName()
                        }
                    }) {
                        Text("Submit")
                            .font(.custom("Inter18pt-SemiBold", size: 16))
                            .foregroundColor(.white)
                            .lineSpacing(8) // lineHeight 24dp
                            .frame(maxWidth: .infinity)
                            .frame(height: 55)
                            .background(
                                RoundedRectangle(cornerRadius: 20)
                                    .fill(Color(UIColor(red: 0x03/255.0, green: 0x2F/255.0, blue: 0x60/255.0, alpha: 1.0))) // #032F60
                            )
                    }
                    .padding(.horizontal, 25)
                    .padding(.top, 28)
                    .padding(.bottom, 20)
                    .disabled(isLoading)
                    
                    // if isLoading {
                    //     HorizontalProgressBar()
                    //         .frame(width: 40, height: 2)
                    //         .padding(.top, 10)
                    // }
                }
                .frame(width: 307)
                .fixedSize(horizontal: false, vertical: true)
                .background(Color("cardBackgroundColornew"))
                .cornerRadius(10)
                .shadow(color: Color.black.opacity(0.25), radius: 12, x: 0, y: 6)
                
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            // Auto-focus TextField when dialog appears
            if !knownName.isEmpty { name = knownName }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                if knownName.isEmpty { isNameFocused = true } else { isAgeFocused = true }
            }
        }
    }
    
    private func submitName() {
        let uid = UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? "0"
        let fullName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let genderValue = gender
        let ageValue = WhatsYourNameDialog.parseAge(age).map(String.init) ?? ""
        
        let urlString = Constant.baseURL + "create_name"
        guard let url = URL(string: urlString) else {
            print("🚫 Invalid URL: \(urlString)")
            isLoading = false
            return
        }
        
        var request = URLRequest(url: url)
        request.addEnclosureSession()
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        
        // Form values must escape "&", "+", "=" too (.urlQueryAllowed keeps them, so "Ram & Sham" broke).
        var formSafe = CharacterSet.alphanumerics
        formSafe.insert(charactersIn: "-._~")
        func enc(_ v: String) -> String { v.addingPercentEncoding(withAllowedCharacters: formSafe) ?? "" }
        let bodyString = "uid=\(enc(uid))&full_name=\(enc(fullName))&gender=\(enc(genderValue))&age=\(enc(ageValue))"
        request.httpBody = bodyString.data(using: .utf8)
        
        print("📤 API: create_name")
        print("📤 Parameters: uid=\(uid), full_name=\(fullName), gender=\(genderValue), age=\(ageValue)")
        
        URLSession.shared.dataTask(with: request) { data, response, error in
            DispatchQueue.main.async {
                isLoading = false
                
                if let error = error {
                    print("🚫 Network Error: \(error.localizedDescription)")
                    Constant.showToast(message: "Network error. Please try again.")
                    return
                }
                
                guard let httpResponse = response as? HTTPURLResponse else {
                    print("🚫 Invalid Response")
                    return
                }
                
                guard let data = data else {
                    print("🚫 No data received")
                    return
                }
                
                do {
                    let json = try JSONSerialization.jsonObject(with: data, options: []) as? [String: Any]
                    print("📩 Response JSON: \(json ?? [:])")
                    
                    if let errorCodeString = json?["error_code"] as? String,
                       let errorCode = Int(errorCodeString),
                       errorCode == 200 {
                        // Success - save nameSAved and full_name
                        UserDefaults.standard.set("nameSAved", forKey: "nameSAved")
                        UserDefaults.standard.set(fullName, forKey: Constant.full_name)
                        UserDefaults.standard.set(genderValue, forKey: Constant.GENDER_KEY)
                        UserDefaults.standard.set(ageValue, forKey: Constant.AGE_KEY)
                        
                        print("✅ Name saved successfully")
                        // A new account: the live tutorial starts once this dialog is gone
                        DispatchQueue.main.async { LiveTutorial.shared.newAccount() }
                        withAnimation(.easeOut) {
                            isPresented = false
                        }
                    } else {
                        let message = json?["message"] as? String ?? "Unknown error"
                        print("🚫 API returned an error: \(message)")
                        Constant.showToast(message: message)
                    }
                } catch {
                    print("🚫 JSON Parsing Error: \(error.localizedDescription)")
                    Constant.showToast(message: "Failed to parse response")
                }
            }
        }.resume()
    }

    private func genderTile(value: String, title: String, icon: String) -> some View {
        let selected = gender == value
        let theme = Color(hex: Constant.themeColor)
        return Button(action: {
            isAgeFocused = false
            isNameFocused = false
            gender = value
        }) {
            HStack(spacing: 8) {
                Image(icon)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 22, height: 22)
                    .foregroundColor(selected ? .white : Color("gray3"))
                Text(title)
                    .font(.custom("Inter18pt-Regular", size: 16))
                    .foregroundColor(selected ? .white : Color("TextColor"))
            }
            .frame(maxWidth: .infinity)
            .frame(height: 55)
            .background(
                RoundedRectangle(cornerRadius: 15)
                    .fill(selected ? theme : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 15)
                    .stroke(selected ? theme : Color("gray3"), lineWidth: 1.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Returns the age if it is 1...120, otherwise nil.
    static func parseAge(_ raw: String) -> Int? {
        guard let a = Int(raw.trimmingCharacters(in: .whitespaces)), (1...120).contains(a) else { return nil }
        return a
    }
}

import Alamofire
import Foundation
import AVFoundation
import SwiftUI
import Photos
import Contacts
import UserNotifications

class ApiService {
    static let shared = ApiService()
    @State private var isActive = false

    private init() {}

    func uploadUserContactList(uid: String, fileURL: URL?, fileName: String?, countryCodeKey: String?, completion: @escaping (Bool, String) -> Void) {
        let endpoint = Constant.baseURL + "upload_user_contact_list"
        let headers: HTTPHeaders = [
            "Content-Type": "multipart/form-data"
        ]

        EnclosureAF.upload(
            multipartFormData: { multipartFormData in
                if let fileURL = fileURL, let fileName = fileName {
                    multipartFormData.append(fileURL, withName: "cjson", fileName: fileName, mimeType: "application/json")
                }
                multipartFormData.append(Data(uid.utf8), withName: "uid")
            },
            to: endpoint,
            method: .post,
            headers: headers
        ).response { response in
            if let data = response.data, let rawResponse = String(data: data, encoding: .utf8) {

                // JSON डेटा वेगळा करा
                if let jsonStartIndex = rawResponse.range(of: "{") {
                    let jsonString = String(rawResponse[jsonStartIndex.lowerBound...]) // फक्त JSON ठेवा
                    if let jsonData = jsonString.data(using: .utf8) {
                        do {
                            if let jsonResponse = try JSONSerialization.jsonObject(with: jsonData, options: []) as? [String: Any] {

                                if let errorCode = jsonResponse["error_code"] as? String, errorCode == "200" {
                                    completion(true, "Contact list uploaded successfully.")
                                } else {
                                    let message = jsonResponse["message"] as? String ?? "Unknown error"
                                    completion(false, message)
                                }
                            }
                        } catch {
                            completion(false, "JSON Parsing Error")
                        }
                    }
                } else {
                    completion(false, "Invalid Response Format")
                }
            } else {
                completion(false, "No Response Data")
            }
        }
    }


    func saveContactFile(fileName: String, completion: @escaping (Bool, String) -> Void) {
        let url = Constant.baseURL + "PageController/contact_file_save"
        let parameters: [String: String] = ["file_name": fileName]

        EnclosureAF.request(url, method: .get, parameters: parameters)
            .validate()
            .responseJSON { response in
                switch response.result {
                case .success(let data):
                    if let json = data as? [String: Any],
                       let status = json["status"] as? String,
                       let message = json["message"] as? String {

                        let isSuccess = (status.lowercased() == "success") // ✅ Success चेक
                        completion(isSuccess, message)
                    } else {
                        completion(false, "Invalid response")
                    }
                case .failure(let error):
                    completion(false, error.localizedDescription)
                }
            }
    }


    func lockScreen(uid: String, lockScreen: String, lockScreenPin: String, lock3: String, completion: @escaping (Bool, String) -> Void) {
        let url = Constant.baseURL + "lock_screen"
        let parameters: [String: Any] = [
            "uid": uid,
            "lock_screen": lockScreen,
            "lock_screen_pin": lockScreenPin
        ]


        EnclosureAF.request(url, method: .post, parameters: parameters, encoding: URLEncoding.default)
            .validate(statusCode: 200..<500)
            .responseJSON { response in

                // Debug: Print raw response
                if let data = response.data, let rawString = String(data: data, encoding: .utf8) {
                }

                switch response.result {
                case .success(let value):

                    if let json = value as? [String: Any],
                       let errorCodeString = json["error_code"] as? String,
                       let errorCode = Int(errorCodeString),
                       let message = json["message"] as? String {


                        if errorCode == 200 {
                            DispatchQueue.main.async {
                                if lockScreen == "1" {
                                    UserDefaults.standard.set(lockScreenPin, forKey: "lockKey")
                                    
                                    // Check if this is sleep mode activation
                                    // If sleepKey is set, this is sleep mode - keep sleepKeyCheckOFF as "on"
                                    // Otherwise, clear sleepKeyCheckOFF (normal lock screen setup)
                                    let sleepKey = UserDefaults.standard.string(forKey: Constant.sleepKey) ?? ""
                                    let currentSleepKeyCheckOFF = UserDefaults.standard.string(forKey: Constant.sleepKeyCheckOFF) ?? ""
                                    
                                    if sleepKey == Constant.sleepKey {
                                        // Sleep mode - keep sleepKeyCheckOFF as "on" (already set in handleSleepSeekbarComplete)
                                        UserDefaults.standard.set("on", forKey: Constant.sleepKeyCheckOFF)
                                    } else {
                                        // Normal lock screen setup - clear sleepKeyCheckOFF
                                    UserDefaults.standard.set("", forKey: Constant.sleepKeyCheckOFF)
                                    }
                                    
                                    let finalSleepKeyCheckOFF = UserDefaults.standard.string(forKey: Constant.sleepKeyCheckOFF) ?? ""


                                    if lockScreenPin == "360" && UserDefaults.standard.string(forKey: Constant.sleepKey) == Constant.sleepKey {
                                        Constant.showToast(message: "Sleep mode activated !")
                                        completion(true, "Sleep mode is activated !!")
                                    } else {

                                        // TODO: MAIN ACTIVITY HERE NEED TO CALL

                                        Constant.showToast(message: "Screen locked !")
                                        completion(true, "Screen locked!")
                                    }
                                } else if lockScreen == "0" {
                                    if lock3 == "lock3" {

                                        // TODO: NEED TO CALL LOCKSCREEN.SWIFT ACTIVITY HERE

                                        self.isActive = true

                                        NavigationLink(
                                            destination: LockScreenView(),
                                            isActive: self.$isActive
                                        ) {
                                            EmptyView() // Hidden Navigation Link
                                        }



                                        completion(true, "Navigate to lock screen")
                                    } else if message == "Screen unlocked !" {

                                        // Clear sleep mode if it was set (matching Android logic)
                                        if let sleepKey = UserDefaults.standard.string(forKey: Constant.sleepKey), sleepKey == Constant.sleepKey {
                                            UserDefaults.standard.set("", forKey: Constant.sleepKey)
                                            UserDefaults.standard.set("", forKey: Constant.sleepKeyCheckOFF) // Clear sleepKeyCheckOFF (not set to constant name)
                                        }

                                        // TODO: MAIN ACTIVITY HERE NEED TO CALL pass data lockScreen to main activity use below commented android code
                                        // Android: Intent intent = new Intent(mContext, MainActivityOld.class);
                                        //          intent.putExtra("lockSuccess", "lockSuccess");
                                        //          mContext.startActivity(intent);
                                        // Navigation is handled in lockScreen2.swift completion handler


                                        completion(true, message)
                                    } else {
                                        completion(false, message)
                                    }
                                }
                            }
                        } else {
                            completion(false, message)
                        }
                    } else {
                        completion(false, "Invalid response format")
                    }
                case .failure(let error):
                    completion(false, error.localizedDescription)
                }
            }
    }






    //TODO: form data - Postman

    func reSendOtpForget(mobile_no: String, completion: @escaping (Bool, String) -> Void) {
        let url = Constant.baseURL + "send_otp_common"
        let parameters: [String: Any] = [
            "mobile_no": mobile_no,

        ]

        EnclosureAF.request(url, method: .post, parameters: parameters, encoding: URLEncoding.default)
            .validate()
            .responseJSON { response in

                // Debug: Print raw response
                if let data = response.data, let rawString = String(data: data, encoding: .utf8) {
                }

                switch response.result {
                case .success(let value):

                    if let json = value as? [String: Any],
                       let errorCodeString = json["error_code"] as? String, // String म्हणून घ्या
                       let errorCode = Int(errorCodeString),

                        let message = json["message"] as? String {


                        if errorCode == 200 {
                            completion(true, message)
                            DispatchQueue.main.async {


                            }
                        } else {
                            completion(false, message)
                            completion(false, message)
                            Constant.showToast(message: message)
                        }
                    } else {
                        completion(false, "Invalid response format")
                    }
                case .failure(let error):
                    completion(false, error.localizedDescription)
                }
            }
    }





    //TODO: form data - Postman

    func verify_otp_for_forgetOtp(uid: String,otp: String, completion: @escaping (Bool, String) -> Void) {
        let url = Constant.baseURL + "verify_otp_common"
        let parameters: [String: Any] = [
            "uid": uid,
            "otp": otp

        ]


        EnclosureAF.request(url, method: .post, parameters: parameters, encoding: URLEncoding.default)
            .validate()
            .responseJSON { response in

                // Debug: Print raw response
                if let data = response.data, let rawString = String(data: data, encoding: .utf8) {
                }

                switch response.result {
                case .success(let value):

                    if let json = value as? [String: Any],
                       let errorCodeString = json["error_code"] as? String, // String म्हणून घ्या
                       let errorCode = Int(errorCodeString),

                        let message = json["message"] as? String {


                        if errorCode == 200 {
                            completion(true, message)
                            DispatchQueue.main.async {




                            }
                        } else {
                            completion(false, message)
                            completion(false, message)

                        }
                    } else {
                        completion(false, "Invalid response format")
                    }
                case .failure(let error):
                    completion(false, error.localizedDescription)
                }
            }
    }





    //TODO: form data - Postman

    func forget_lock_screen(uid: String, mobile_no: String, completion: @escaping (Bool, String, [String: Any]?) -> Void) {
        let url = Constant.baseURL + "forget_lock_screen"
        let parameters: [String: Any] = [
            "uid": uid,
            "mobile_no": mobile_no
        ]


        EnclosureAF.request(url, method: .post, parameters: parameters, encoding: URLEncoding.default)
            .validate()
            .responseJSON { response in

                if let data = response.data, let rawString = String(data: data, encoding: .utf8) {
                }

                switch response.result {
                case .success(let value):

                    if let json = value as? [String: Any],
                       let success = json["success"] as? String,
                       let errorCodeString = json["error_code"] as? String,
                       let errorCode = Int(errorCodeString),
                       let message = json["message"] as? String {


                        // "data" मधील सर्व व्हॅल्यू काढणे
                        var extractedData: [String: Any]? = nil
                        if let dataArray = json["data"] as? [[String: Any]], let firstItem = dataArray.first {
                            extractedData = firstItem
                        }

                        if errorCode == 200 {
                            completion(true, message, extractedData)
                        } else {
                            completion(false, message, extractedData)
                        }
                    } else {
                        completion(false, "Invalid response format", nil)
                    }
                case .failure(let error):
                    completion(false, error.localizedDescription, nil)
                }
            }

    }




    static func get_user_active_chat_list(uid: String, completion: @escaping (Bool, String, [UserActiveContactModel]?, String?) -> Void) {
        let url = Constant.baseURL+"get_user_active_chat_list"
        let parameters: [String: Any] = ["uid": uid]
        

        EnclosureAF.request(url, method: .post, parameters: parameters, encoding: URLEncoding.default)
            .validate()
            .responseData { response in
                let statusCode = response.response?.statusCode ?? 0
                let bodyString = response.data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                
                switch response.result {
                case .success(let data):
                    if let rawString = String(data: data, encoding: .utf8) {
                    }
                    
                    do {
                        let decoded = try JSONDecoder().decode(UserContactResponse.self, from: data)
                        let chatList = decoded.data ?? []
                        let message = decoded.message.lowercased()
                        let myDeviceType = decoded.myDeviceType
                        
                        if let dt = myDeviceType, !dt.isEmpty {
                        }
                        
                        // Print detailed contact information including FCM tokens
                        for (index, contact) in chatList.enumerated() {
                        }
                        
                        // Treat "Data not found" as success with empty data, not an error
                        if decoded.errorCode == "200" || message.contains("data not found") || message.contains("no data") {
                            // Success case: return empty array if no data; pass my_device_type from API for sender in send_notification_api
                            completion(true, "", chatList, myDeviceType)
                        } else {
                            // Actual error case
                            completion(false, decoded.message, chatList, nil)
                        }
                    } catch {
                        
                        // Try to extract data from raw response if decoding fails
                        if let rawString = String(data: data, encoding: .utf8),
                           let jsonData = rawString.data(using: .utf8),
                           let json = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] {
                            
                            let errorCode = json["error_code"] as? String ?? ""
                            let message = json["message"] as? String ?? ""
                            let lowerMessage = message.lowercased()
                            
                            
                            // If error_code is "200" and message is "Success", treat as success even if decoding failed
                            if errorCode == "200" && (lowerMessage == "success" || lowerMessage.contains("success")) {
                                
                                // Try to manually parse the data array
                                var parsedChatList: [UserActiveContactModel] = []
                                if let dataArray = json["data"] as? [[String: Any]] {
                                    
                                    for (index, item) in dataArray.enumerated() {
                                        do {
                                            let itemData = try JSONSerialization.data(withJSONObject: item)
                                            let chatItem = try JSONDecoder().decode(UserActiveContactModel.self, from: itemData)
                                            parsedChatList.append(chatItem)
                                            
                                            // Print detailed contact information including FCM tokens
                                        } catch {
                                        }
                                    }
                                    
                                    let myDeviceType = json["my_device_type"] as? String
                                    completion(true, "", parsedChatList, myDeviceType)
                                } else {
                                    let myDeviceType = json["my_device_type"] as? String
                                    completion(true, "", [], myDeviceType)
                                }
                            } else if lowerMessage.contains("data not found") || lowerMessage.contains("no data") {
                                let myDeviceType = json["my_device_type"] as? String
                                completion(true, "", [], myDeviceType)
                            } else {
                                completion(false, message.isEmpty ? "Decoding failed: \(error.localizedDescription)" : message, nil, nil)
                            }
                        } else {
                            completion(false, "Decoding failed: \(error.localizedDescription)", nil, nil)
                        }
                    }

                case .failure(let error):
                    let failBody = response.data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                    completion(false, error.localizedDescription, nil, nil)
                }
            }
    }
    
    // Get individual chatting details (matching Android Webservice.get_individual_chatting)
    static func get_individual_chatting(
        uid: String,
        friendId: String,
        completion: @escaping (Bool, String, String, String) -> Void
    ) {
        let url = Constant.baseURL + "reset_notification_count"
        let parameters: [String: Any] = ["uid": uid, "friend_id": friendId]
        
        
        EnclosureAF.request(url, method: .post, parameters: parameters, encoding: URLEncoding.default)
            .validate()
            .responseJSON { response in
                
                switch response.result {
                case .success(let value):
                    guard let json = value as? [String: Any] else {
                        completion(false, "Invalid response format", "0", "0")
                        return
                    }
                    
                    let errorCode: Int
                    if let errorCodeInt = json["error_code"] as? Int {
                        errorCode = errorCodeInt
                    } else if let errorCodeString = json["error_code"] as? String,
                              let errorCodeInt = Int(errorCodeString) {
                        errorCode = errorCodeInt
                    } else {
                        errorCode = 0
                    }
                    
                    let message = json["message"] as? String ?? ""
                    
                    func stringValue(_ value: Any?) -> String? {
                        if let str = value as? String { return str }
                        if let intVal = value as? Int { return String(intVal) }
                        if let doubleVal = value as? Double { return String(Int(doubleVal)) }
                        return nil
                    }
                    
                    let dataDict = json["data"] as? [String: Any]
                    let dataArrayFirst = (json["data"] as? [[String: Any]])?.first
                    
                    let limitStatusCandidates: [Any?] = [
                        dataDict?["limit_status"],
                        dataDict?["limitStatus"],
                        dataArrayFirst?["limit_status"],
                        dataArrayFirst?["limitStatus"],
                        json["limit_status"],
                        json["limitStatus"]
                    ]
                    
                    let totalMsgLimitCandidates: [Any?] = [
                        dataDict?["total_msg_limit"],
                        dataDict?["totalMsgLimit"],
                        dataDict?["msg_limit"],
                        dataArrayFirst?["total_msg_limit"],
                        dataArrayFirst?["totalMsgLimit"],
                        dataArrayFirst?["msg_limit"],
                        json["total_msg_limit"],
                        json["totalMsgLimit"],
                        json["msg_limit"]
                    ]
                    
                    let limitStatus = limitStatusCandidates
                        .compactMap { stringValue($0) }
                        .first ?? "0"
                    
                    let totalMsgLimit = totalMsgLimitCandidates
                        .compactMap { stringValue($0) }
                        .first ?? "0"
                    
                    
                    if errorCode == 200 {
                        completion(true, message, limitStatus, totalMsgLimit)
                    } else {
                        completion(false, message, limitStatus, totalMsgLimit)
                    }
                    
                case .failure(let error):
                    completion(false, error.localizedDescription, "0", "0")
                }
            }
    }
    
    // Delete individual user chat
    static func delete_individual_user_chatting(uid: String, friendId: String, completion: @escaping (Bool, String) -> Void) {
        let url = Constant.baseURL + "delete_individual_user_chatting"
        let parameters: [String: Any] = ["uid": uid, "friend_id": friendId]
        
        
        EnclosureAF.request(url, method: .post, parameters: parameters, encoding: URLEncoding.default)
            .validate()
            .responseJSON { response in
                
                switch response.result {
                case .success(let value):
                    if let json = value as? [String: Any] {
                        
                        if let errorCodeString = json["error_code"] as? String,
                           let errorCode = Int(errorCodeString),
                           errorCode == 200 {
                            let message = json["message"] as? String ?? "Chat deleted successfully"
                            completion(true, message)
                        } else {
                            let message = json["message"] as? String ?? "Failed to delete chat"
                            completion(false, message)
                        }
                    } else {
                        completion(false, "Invalid response format")
                    }
                    
                case .failure(let error):
                    completion(false, error.localizedDescription)
                }
            }
    }
    
    // Delete individual chatting message (matching Android Webservice.delete_chatingindivisual)
    static func delete_chatingindivisual(modelId: String, senderId: String, receiverId: String, completion: @escaping (Bool, String) -> Void) {
        let url = Constant.baseURL + "delete_chatingindivisual"
        let parameters: [String: Any] = [
            "model_id": modelId,
            "sender_id": senderId,
            "receiver_id": receiverId
        ]
        
        
        EnclosureAF.request(url, method: .post, parameters: parameters, encoding: URLEncoding.default)
            .validate()
            .responseJSON { response in
                
                switch response.result {
                case .success(let value):
                    if let json = value as? [String: Any] {
                        let message = json["message"] as? String ?? "Message deleted successfully"
                        completion(true, message)
                    } else {
                        completion(false, "Invalid response format")
                    }
                    
                case .failure(let error):
                    completion(false, error.localizedDescription)
                }
            }
    }
    
    // Delete voice call log
    static func delete_voice_call_log(uid: String, friendId: String, callType: String, completion: @escaping (Bool, String) -> Void) {
        let url = Constant.baseURL + "delete_voice_call_log"
        let parameters: [String: Any] = ["uid": uid, "f_id": friendId, "call_type": callType]
        
        
        EnclosureAF.request(url, method: .post, parameters: parameters, encoding: URLEncoding.default)
            .validate()
            .responseJSON { response in
                
                switch response.result {
                case .success(let value):
                    if let json = value as? [String: Any] {
                        
                        if let errorCodeString = json["error_code"] as? String,
                           let errorCode = Int(errorCodeString),
                           errorCode == 200 {
                            let message = json["message"] as? String ?? "Call log deleted successfully"
                            completion(true, message)
                        } else {
                            let message = json["message"] as? String ?? "Failed to delete call log"
                            completion(false, message)
                        }
                    } else {
                        completion(false, "Invalid response format")
                    }
                    
                case .failure(let error):
                    completion(false, error.localizedDescription)
                }
            }
    }
    
    // Clear voice calling list - deletes all voice call logs
    static func clear_voice_calling_list(uid: String, callType: String, completion: @escaping (Bool, String) -> Void) {
        let url = Constant.baseURL + "clear_voice_calling_list"
        let parameters: [String: Any] = ["uid": uid, "call_type": callType]
        
        
        EnclosureAF.request(url, method: .post, parameters: parameters, encoding: URLEncoding.default)
            .validate()
            .responseJSON { response in
                
                switch response.result {
                case .success(let value):
                    if let json = value as? [String: Any] {
                        
                        if let errorCode = json["error_code"] as? Int,
                           errorCode == 200 {
                            let message = json["message"] as? String ?? "All call logs cleared successfully"
                            completion(true, message)
                        } else {
                            let message = json["message"] as? String ?? "Failed to clear call logs"
                            completion(false, message)
                        }
                    } else {
                        completion(false, "Invalid response format")
                    }
                    
                case .failure(let error):
                    completion(false, error.localizedDescription)
                }
            }
    }
    
    // Clear video calling list - deletes all video call logs
    static func clear_video_calling_list(uid: String, callType: String, completion: @escaping (Bool, String) -> Void) {
        let url = Constant.baseURL + "clear_video_calling_list"
        let parameters: [String: Any] = ["uid": uid, "call_type": callType]
        
        
        EnclosureAF.request(url, method: .post, parameters: parameters, encoding: URLEncoding.default)
            .validate()
            .responseJSON { response in
                
                switch response.result {
                case .success(let value):
                    if let json = value as? [String: Any] {
                        
                        if let errorCode = json["error_code"] as? Int,
                           errorCode == 200 {
                            let message = json["message"] as? String ?? "All video call logs cleared successfully"
                            completion(true, message)
                        } else {
                            let message = json["message"] as? String ?? "Failed to clear video call logs"
                            completion(false, message)
                        }
                    } else {
                        completion(false, "Invalid response format")
                    }
                    
                case .failure(let error):
                    completion(false, error.localizedDescription)
                }
            }
    }
    
    // Delete video call log
    static func delete_video_call_log(uid: String, friendId: String, callType: String, completion: @escaping (Bool, String) -> Void) {
        let url = Constant.baseURL + "delete_video_call_log"
        let parameters: [String: Any] = ["uid": uid, "f_id": friendId, "call_type": callType]
        
        
        EnclosureAF.request(url, method: .post, parameters: parameters, encoding: URLEncoding.default)
            .validate()
            .responseJSON { response in
                
                switch response.result {
                case .success(let value):
                    if let json = value as? [String: Any] {
                        
                        if let errorCodeString = json["error_code"] as? String,
                           let errorCode = Int(errorCodeString),
                           errorCode == 200 {
                            let message = json["message"] as? String ?? "Video call log deleted successfully"
                            completion(true, message)
                        } else {
                            let message = json["message"] as? String ?? "Failed to delete video call log"
                            completion(false, message)
                        }
                    } else {
                        completion(false, "Invalid response format")
                    }
                    
                case .failure(let error):
                    completion(false, error.localizedDescription)
                }
            }
    }
    
    // Delete group
    static func delete_groupp(groupId: String, completion: @escaping (Bool, String) -> Void) {
        let url = Constant.baseURL + "delete_groupp"
        let parameters: [String: Any] = ["group_id": groupId]
        
        
        EnclosureAF.request(url, method: .post, parameters: parameters, encoding: URLEncoding.default)
            .validate()
            .responseJSON { response in
                
                switch response.result {
                case .success(let value):
                    if let json = value as? [String: Any] {
                        
                        if let errorCodeString = json["error_code"] as? String,
                           let errorCode = Int(errorCodeString),
                           errorCode == 200 {
                            let message = json["message"] as? String ?? "Group deleted successfully"
                            completion(true, message)
                        } else {
                            let message = json["message"] as? String ?? "Failed to delete group"
                            completion(false, message)
                        }
                    } else {
                        completion(false, "Invalid response format")
                    }
                    
                case .failure(let error):
                    completion(false, error.localizedDescription)
                }
            }
    }



    // MARK: - Settings API Methods
    static func get_profile(uid: String, completion: @escaping (Bool, GetProfileModel?, String) -> Void) {
        let url = Constant.baseURL+"get_profile"
        let parameters: [String: Any] = ["uid": uid]

        EnclosureAF.request(url, method: .post, parameters: parameters, encoding: URLEncoding.default)
            .validate()
            .responseData { response in
                switch response.result {
                case .success(let data):
                    do {
                        let decoded = try JSONDecoder().decode(GetProfileResponse.self, from: data)
                        if decoded.error_code == "200", let profile = decoded.data.first {
                            completion(true, profile, decoded.message)
                        } else {
                            completion(false, nil, decoded.message)
                        }
                    } catch {
                        completion(false, nil, "Decoding failed")
                    }

                case .failure(let error):
                    completion(false, nil, error.localizedDescription)
                }
            }
    }
    
    static func update_profile(data: [String: Any], completion: @escaping (Bool, String) -> Void) {
        let url = Constant.baseURL+"update_profile"
        
        EnclosureAF.request(url, method: .post, parameters: data, encoding: URLEncoding.default)
            .validate()
            .responseData { response in
                switch response.result {
                case .success(let data):
                    do {
                        if let json = try JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] {
                            let errorCode = json["error_code"] as? String ?? ""
                            let message = json["message"] as? String ?? "Unknown error"
                            
                            if errorCode == "200" {
                                completion(true, message)
                            } else {
                                completion(false, message)
                            }
                        } else {
                            completion(false, "Invalid response format")
                        }
                    } catch {
                        completion(false, "Response parsing failed")
                    }

                case .failure(let error):
                    completion(false, error.localizedDescription)
                }
            }
    }

    static func get_profile_YouFragment(uid: String, completion: @escaping (Bool, String, [GetProfileModel]?) -> Void) {
        let url = Constant.baseURL+"get_profile"
        let parameters: [String: Any] = ["uid": uid]

        EnclosureAF.request(url, method: .post, parameters: parameters, encoding: URLEncoding.default)
            .validate()
            .responseData { response in
                switch response.result {
                case .success(let data):
                    do {
                        let decoded = try JSONDecoder().decode(GetProfileResponse.self, from: data)
                        if decoded.error_code == "200" {
                            completion(true, decoded.message, decoded.data)
                        } else {
                            completion(false, decoded.message, decoded.data)
                        }
                    } catch {
                        completion(false, "Decoding failed", nil)
                    }

                case .failure(let error):
                    completion(false, error.localizedDescription, nil)
                }
            }
    }

    static func get_group_list(uid: String, completion: @escaping (Bool, String, [GroupListItem]) -> Void) {
        let url = Constant.baseURL + "get_group_list"
        let parameters: [String: Any] = ["uid": uid]
        
        EnclosureAF.request(url, method: .post, parameters: parameters, encoding: URLEncoding.default)
            .validate()
            .responseData { response in
                switch response.result {
                case .success(let data):
                    if let raw = String(data: data, encoding: .utf8) {
                    }
                    do {
                        let decoded = try JSONDecoder().decode(GroupListResponse.self, from: data)
                        if decoded.error_code == "200" {
                            completion(true, decoded.message, decoded.data ?? [])
                        } else {
                            completion(false, decoded.message, decoded.data ?? [])
                        }
                    } catch {
                        completion(false, "Decoding failed", [])
                    }
                    
                case .failure(let error):
                    completion(false, error.localizedDescription, [])
                }
            }
    }
    
    static func create_group_for_chatting(uid: String, groupName: String, invitedFriendList: String, groupIcon: URL?, completion: @escaping (Bool, String) -> Void) {
        let url = Constant.baseURL + "create_group_for_chatting"
        
        EnclosureAF.upload(
            multipartFormData: { multipartFormData in
                multipartFormData.append(Data(uid.utf8), withName: "uid")
                multipartFormData.append(Data(groupName.utf8), withName: "group_name")
                multipartFormData.append(Data(invitedFriendList.utf8), withName: "invited_friend_list")
                
                if let iconURL = groupIcon {
                    multipartFormData.append(iconURL, withName: "group_icon", fileName: "group_icon.jpg", mimeType: "image/jpeg")
                } else {
                    multipartFormData.append(Data("".utf8), withName: "group_icon")
                }
            },
            to: url,
            method: .post
        )
        .validate()
        .responseData { response in
            switch response.result {
            case .success(let data):
                if let raw = String(data: data, encoding: .utf8) {
                }
                do {
                    if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let errorCode = json["error_code"] as? String {
                        let message = json["message"] as? String ?? ""
                        if errorCode == "200" {
                            completion(true, message)
                        } else {
                            completion(false, message)
                        }
                    } else {
                        completion(false, "Invalid response format")
                    }
                } catch {
                    completion(false, "Decoding failed")
                }
                
            case .failure(let error):
                completion(false, error.localizedDescription)
            }
        }
    }



    static func get_user_profile_images_youFragment(uid: String, completion: @escaping (Bool, String, [GetUserProfileImagesModel]?) -> Void) {
        let url = Constant.baseURL+"get_user_profile_images"
        let parameters: [String: Any] = ["uid": uid]

        EnclosureAF.request(url, method: .post, parameters: parameters, encoding: URLEncoding.default)
            .validate()
            .responseData { response in
                switch response.result {
                case .success(let data):
                    do {
                        let decoded = try JSONDecoder().decode(GetUserProfileImagesResponse.self, from: data)
                        if decoded.error_code == "200" {
                            completion(true, decoded.message, decoded.data)
                        } else {
                            completion(false, decoded.message, decoded.data)
                        }
                    } catch {
                        completion(false, "Decoding failed", nil)
                    }

                case .failure(let error):
                    completion(false, error.localizedDescription, nil)
                }
            }
    }


    static func get_user_profile_images_EditProfile(uid: String, completion: @escaping (Bool, String, [GetUserProfileImagesModel]?) -> Void) {
        let url = Constant.baseURL+"get_user_profile_images"
        let parameters: [String: Any] = ["uid": uid]

        EnclosureAF.request(url, method: .post, parameters: parameters, encoding: URLEncoding.default)
            .validate()
            .responseData { response in
                switch response.result {
                case .success(let data):
                    do {
                        let decoded = try JSONDecoder().decode(GetUserProfileImagesResponse.self, from: data)
                        if decoded.error_code == "200" {
                            completion(true, decoded.message, decoded.data)
                        } else {
                            completion(false, decoded.message, decoded.data)
                        }
                    } catch {
                        completion(false, "Decoding failed", nil)
                    }

                case .failure(let error):
                    completion(false, error.localizedDescription, nil)
                }
            }
    }




    /// - Parameters:
    ///   - gender: "male" | "female" (nil = don't send)
    ///   - age: age in years, "1"..."120" (nil = don't send)
    static func profile_update(uid: String, full_name: String, caption: String, gender: String? = nil, age: String? = nil, photo: Data?, completion: @escaping (Bool, String) -> Void) {
        let url = Constant.baseURL + "profile_update"

        EnclosureAF.upload(multipartFormData: { formData in
            formData.append(Data(uid.utf8), withName: "uid")
            formData.append(Data(full_name.utf8), withName: "full_name")
            formData.append(Data(caption.utf8), withName: "caption")
            if let gender = gender, !gender.isEmpty {
                formData.append(Data(gender.utf8), withName: "gender")
            }
            if let age = age, !age.isEmpty {
                formData.append(Data(age.utf8), withName: "age")
            }

            // Attach image if provided
            if let imageData = photo {
                formData.append(imageData, withName: "photo", fileName: "profile.jpg", mimeType: "image/jpeg")
            }

        }, to: url)
        .validate()
        .responseData { response in
            switch response.result {
            case .success(let data):
                do {
                    let decoded = try JSONDecoder().decode(GlobalResponse.self, from: data)
                    completion(decoded.error_code == "200", decoded.message)
                } catch {
                    completion(false, "Decoding failed")
                }
            case .failure(let error):
                completion(false, error.localizedDescription)
            }
        }
    }


    static func get_profile_EditProfile(uid: String, completion: @escaping (Bool, String, [GetProfileModel]?) -> Void) {
        let url = Constant.baseURL+"get_profile"
        let parameters: [String: Any] = ["uid": uid]

        EnclosureAF.request(url, method: .post, parameters: parameters, encoding: URLEncoding.default)
            .validate()
            .responseData { response in
                switch response.result {
                case .success(let data):
                    do {
                        let decoded = try JSONDecoder().decode(GetProfileResponse.self, from: data)
                        if decoded.error_code == "200" {
                            completion(true, decoded.message, decoded.data)
                        } else {
                            completion(false, decoded.message, decoded.data)
                        }
                    } catch {
                        completion(false, "Decoding failed", nil)
                    }

                case .failure(let error):
                    completion(false, error.localizedDescription, nil)
                }
            }
    }



    static func upload_user_profile_images(uid: String, photo: Data?, completion: @escaping (Bool, String) -> Void) {
        let url = Constant.baseURL + "upload_user_profile_images"

        EnclosureAF.upload(multipartFormData: { formData in
            formData.append(Data(uid.utf8), withName: "uid")
            // Attach image if provided
            if let imageData = photo {
                formData.append(imageData, withName: "photo", fileName: "profile.jpg", mimeType: "image/jpeg")
            }

        }, to: url)
        .validate()
        .responseData { response in
            switch response.result {
            case .success(let data):
                do {
                    let decoded = try JSONDecoder().decode(GlobalResponse.self, from: data)
                    completion(decoded.error_code == "200", decoded.message)
                } catch {
                    completion(false, "Decoding failed")
                }
            case .failure(let error):
                completion(false, error.localizedDescription)
            }
        }
    }
    
    // MARK: - Fetch Theme Color (matching Android fetchThemeColor in Webservice.java)
    static func fetch_theme_color(uid: String, completion: @escaping (Bool, String, String?) -> Void) {
        let url = Constant.baseURL + "get_theme_color"
        let parameters: [String: Any] = ["uid": uid]
        
        
        EnclosureAF.request(url, method: .post, parameters: parameters, encoding: URLEncoding.default)
            .validate()
            .responseData { response in
                let statusCode = response.response?.statusCode ?? 0
                
                switch response.result {
                case .success(let data):
                    do {
                        let decoded = try JSONDecoder().decode(ThemeColorResponse.self, from: data)
                        
                        if decoded.success == "1", let themeData = decoded.data {
                            let colorCode = themeData.themeColor
                            completion(true, decoded.message, colorCode)
                        } else {
                            completion(false, decoded.message, nil)
                        }
                    } catch {
                        completion(false, "Decoding failed", nil)
                    }
                case .failure(let error):
                    completion(false, error.localizedDescription, nil)
                }
            }
    }
    
    static func upload_theme(uid: String, themeColor: String, completion: @escaping (Bool, String) -> Void) {
        let url = Constant.baseURL + "update_theme"
        let parameters: [String: Any] = [
            "uid": uid,
            "themeColor": themeColor
        ]
        
        
        EnclosureAF.request(url, method: .post, parameters: parameters, encoding: URLEncoding.default)
            .validate()
            .responseData { response in
                switch response.result {
                case .success(let data):
                    do {
                        let decoded = try JSONDecoder().decode(GlobalResponse.self, from: data)
                        completion(decoded.error_code == "200", decoded.message)
                    } catch {
                        completion(false, "Decoding failed")
                    }
                case .failure(let error):
                    completion(false, error.localizedDescription)
                }
            }
    }



    static func delete_user_profile_image(uid: String, completion: @escaping (Bool, String) -> Void) {
        let url = Constant.baseURL+"delete_user_profile_image"
        let parameters: [String: Any] = ["uid": uid]

        EnclosureAF.request(url, method: .post, parameters: parameters, encoding: URLEncoding.default)
            .validate()
            .responseData { response in
                switch response.result {
                case .success(let data):
                    do {
                        let decoded = try JSONDecoder().decode(
                            GlobalResponse.self,
                            from: data
                        )
                        if decoded.error_code == "200" {
                            completion(true, decoded.message)
                        } else {
                            completion(false, decoded.message)
                        }
                    } catch {
                        completion(false, "Decoding failed")
                    }

                case .failure(let error):
                    completion(false, error.localizedDescription)
                }
            }
    }


    static func delete_user_single_status_image(uid: String,id: String ,completion: @escaping (Bool, String) -> Void) {
        let url = Constant.baseURL+"delete_user_single_status_image"
        let parameters: [String: Any] = ["uid": uid,"id": id]

        EnclosureAF.request(url, method: .post, parameters: parameters, encoding: URLEncoding.default)
            .validate()
            .responseData { response in
                switch response.result {
                case .success(let data):
                    do {
                        let decoded = try JSONDecoder().decode(
                            GlobalResponse.self,
                            from: data
                        )
                        if decoded.error_code == "200" {
                            completion(true, decoded.message)
                        } else {
                            completion(false, decoded.message)
                        }
                    } catch {
                        completion(false, "Decoding failed")
                    }

                case .failure(let error):
                    completion(false, error.localizedDescription)
                }
            }
    }



    static func get_user_active_chat_list_for_msgLmt(uid: String, completion: @escaping (Bool, String, [UserActiveContactModel]?, String?) -> Void) {
        let url = Constant.baseURL+"get_user_active_chat_list"
        let parameters: [String: Any] = ["uid": uid]

        EnclosureAF.request(url, method: .post, parameters: parameters, encoding: URLEncoding.default)
            .validate()
            .responseData { response in
                let statusCode = response.response?.statusCode ?? 0
                let bodyString = response.data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                switch response.result {
                case .success(let data):
                    do {
                        let decoded = try JSONDecoder().decode(UserContactResponse.self, from: data)
                        let chatList = decoded.data ?? []
                        let message = decoded.message.lowercased()
                        let myDeviceType = decoded.myDeviceType
                        
                        // Treat "Data not found" as success with empty data, not an error
                        if decoded.errorCode == "200" || message.contains("data not found") || message.contains("no data") {
                            completion(true, "", chatList, myDeviceType)
                        } else {
                            completion(false, decoded.message, chatList, nil)
                        }
                    } catch {
                        // Try to extract message from raw response if decoding fails
                        if let rawString = String(data: data, encoding: .utf8),
                           let jsonData = rawString.data(using: .utf8),
                           let json = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
                           let message = json["message"] as? String {
                            let lowerMessage = message.lowercased()
                            let myDeviceType = json["my_device_type"] as? String
                            if lowerMessage.contains("data not found") || lowerMessage.contains("no data") {
                                completion(true, "", [], myDeviceType)
                            } else {
                                completion(false, message, nil, nil)
                            }
                        } else {
                            completion(false, "Decoding failed: \(error.localizedDescription)", nil, nil)
                        }
                    }

                case .failure(let error):
                    completion(false, error.localizedDescription, nil, nil)
                }
            }
    }


    static func get_message_limit_for_all_users(uid: String, completion: @escaping (Bool, String, [GetMessageLimitForAllUsersModel]?) -> Void) {
        let url = Constant.baseURL+"get_message_limit_for_all_users"
        let parameters: [String: Any] = ["uid": uid]

        EnclosureAF.request(url, method: .post, parameters: parameters, encoding: URLEncoding.default)
            .validate()
            .responseData { response in
                switch response.result {
                case .success(let data):
                    do {
                        let decoded = try JSONDecoder().decode(GetMessageLimitForAllUsersResponse.self, from: data)
                        if decoded.errorCode == "200" {
                            completion(true, decoded.message, decoded.data)
                        } else {
                            completion(false, decoded.message, decoded.data)
                        }
                    } catch {
                        completion(false, "Decoding failed", nil)
                    }

                case .failure(let error):
                    completion(false, error.localizedDescription, nil)
                }
            }
    }
    
    static func set_message_limit_for_all_users(uid: String, msg_limit: String, completion: @escaping (Bool, String) -> Void) {
        let url = Constant.baseURL+"set_message_limit_for_all_users"
        let parameters: [String: Any] = ["uid": uid, "msg_limit": msg_limit]

        EnclosureAF.request(url, method: .post, parameters: parameters, encoding: URLEncoding.default)
            .validate()
            .responseData { response in
                switch response.result {
                case .success(let data):
                    do {
                        if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                           let errorCode = json["error_code"] as? String {
                            let message = json["message"] as? String ?? ""
                            if errorCode == "200" {
                                // Save to UserDefaults
                                UserDefaults.standard.set(msg_limit, forKey: "msg_limitFORALL")
                                completion(true, message)
                            } else {
                                completion(false, message)
                            }
                        } else {
                            completion(false, "Invalid response format")
                        }
                    } catch {
                        completion(false, "Decoding failed")
                    }

                case .failure(let error):
                    completion(false, error.localizedDescription)
                }
            }
    }
    
    // MARK: - Block User Functionality
    static func blockUser(uid: String, blockedUid: String, completion: @escaping (Bool, String) -> Void) {
        let url = Constant.baseURL + "block_user"
        let parameters: [String: Any] = [
            "uid": uid,
            "blocked_uid": blockedUid
        ]
        
        
        EnclosureAF.request(url, method: .post, parameters: parameters, encoding: URLEncoding.default)
            .validate()
            .responseJSON { response in
                switch response.result {
                case .success(let value):
                    if let json = value as? [String: Any],
                       let status = json["status"] as? String,
                       let message = json["message"] as? String {
                        // Treat "info" status with "already blocked" message as success (matching Android)
                        if status.lowercased() == "success" || 
                           (status.lowercased() == "info" && message.lowercased().contains("already blocked")) {
                            completion(true, message)
                        } else {
                            completion(false, message)
                        }
                    } else {
                        completion(false, "Invalid response format")
                    }
                case .failure(let error):
                    if let data = response.data, let errorString = String(data: data, encoding: .utf8) {
                    }
                    completion(false, error.localizedDescription)
                }
            }
    }
    
    // MARK: - Check Block Status
    static func checkIfBlocked(uid: String, receiverId: String, completion: @escaping (Bool, String) -> Void) {
        let url = Constant.baseURL + "is_user_blocked"
        let parameters: [String: Any] = [
            "uid": uid,
            "receiver_id": receiverId
        ]
        
        
        EnclosureAF.request(url, method: .post, parameters: parameters, encoding: URLEncoding.default)
            .validate()
            .responseJSON { response in
                switch response.result {
                case .success:
                    // Status 200 means user is blocked
                    if response.response?.statusCode == 200 {
                        completion(true, "User is blocked")
                    } else {
                        completion(false, "User is not blocked")
                    }
                case .failure(let error):
                    // Status 401 means not blocked
                    if response.response?.statusCode == 401 {
                        completion(false, "User is not blocked")
                    } else {
                        if let data = response.data, let errorString = String(data: data, encoding: .utf8) {
                        }
                        completion(false, error.localizedDescription)
                    }
                }
            }
    }
    
    static func unblockUser(uid: String, blockedUid: String, completion: @escaping (Bool, String) -> Void) {
        let url = Constant.baseURL + "unblock_user"
        let parameters: [String: Any] = [
            "uid": uid,
            "blocked_uid": blockedUid
        ]
        
        
        EnclosureAF.request(url, method: .post, parameters: parameters, encoding: URLEncoding.default)
            .validate()
            .responseJSON { response in
                switch response.result {
                case .success(let value):
                    if let json = value as? [String: Any],
                       let status = json["status"] as? String,
                       let message = json["message"] as? String {
                        if status.lowercased() == "success" {
                            completion(true, message)
                        } else {
                            completion(false, message)
                        }
                    } else {
                        completion(false, "Invalid response format")
                    }
                case .failure(let error):
                    if let data = response.data, let errorString = String(data: data, encoding: .utf8) {
                    }
                    completion(false, error.localizedDescription)
                }
            }
    }
    
    // MARK: - Get Blocked Users Count
    /// Calls get_blocked_users and returns the total count of blocked users.
    static func getBlockedUsersCount(uid: String, completion: @escaping (Int) -> Void) {
        let url = Constant.baseURL + "get_blocked_users"
        let parameters: [String: Any] = ["uid": uid]

        EnclosureAF.request(url, method: .post, parameters: parameters, encoding: URLEncoding.default)
            .responseJSON { response in
                if let json = try? response.result.get() as? [String: Any],
                   let count = json["block_count"] as? Int {
                    completion(count)
                } else {
                    completion(0)
                }
            }
    }

    // MARK: - Get Blocked Users List
    /// Calls get_blocked_users and returns the full list of blocked user models.
    static func getBlockedUsers(uid: String, completion: @escaping ([BlockedUserModel]) -> Void) {
        let url = Constant.baseURL + "get_blocked_users"
        let parameters: [String: Any] = ["uid": uid]

        EnclosureAF.request(url, method: .post, parameters: parameters, encoding: URLEncoding.default)
            .responseJSON { response in
                guard let json = try? response.result.get() as? [String: Any],
                      let array = json["blocked_users"] as? [[String: Any]] else {
                    completion([])
                    return
                }
                let users: [BlockedUserModel] = array.compactMap { dict in
                    guard let uid      = dict["uid"]       as? String,
                          let name     = dict["full_name"] as? String,
                          let photo    = dict["photo"]     as? String else { return nil }
                    return BlockedUserModel(id: uid, fullName: name, photo: photo)
                }
                completion(users)
            }
    }

    static func set_message_limit_for_user_chat(uid: String, friend_id: String, msg_limit: String, completion: @escaping (Bool, String) -> Void) {
        let url = Constant.baseURL+"set_message_limit_for_user_chat"
        let parameters: [String: Any] = ["uid": uid, "friend_id": friend_id, "msg_limit": msg_limit]

        EnclosureAF.request(url, method: .post, parameters: parameters, encoding: URLEncoding.default)
            .validate()
            .responseData { response in
                switch response.result {
                case .success(let data):
                    do {
                        if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                           let errorCode = json["error_code"] as? String {
                            let message = json["message"] as? String ?? ""
                            if errorCode == "200" {
                                completion(true, message)
                            } else {
                                completion(false, message)
                            }
                        } else {
                            completion(false, "Invalid response format")
                        }
                    } catch {
                        completion(false, "Decoding failed")
                    }

                case .failure(let error):
                    completion(false, error.localizedDescription)
                }
            }
    }





    static func get_voice_call_log(uid: String, completion: @escaping (Bool, String, [CallLogSection]?) -> Void) {
        let url = Constant.baseURL + "get_voice_call_log"
        let parameters: [String: Any] = ["uid": uid]
        
        
        EnclosureAF.request(url, method: .post, parameters: parameters, encoding: URLEncoding.default)
            .validate(statusCode: 200..<500)
            .responseData { response in
                
                switch response.result {
                case .success(let data):
                    if let rawString = String(data: data, encoding: .utf8) {
                    }
                    
                    do {
                        let decoded = try JSONDecoder().decode(CallLogResponse.self, from: data)
                        let sections = decoded.data
                        let message = decoded.message
                        let lowerMessage = message.lowercased()
                        
                        if sections.count > 0 {
                            completion(true, message, sections)
                        } else if decoded.errorCode == "200" || lowerMessage.contains("success") || lowerMessage.contains("no data") {
                            completion(true, message, [])
                        } else {
                            completion(false, message, nil)
                        }
                    } catch {
                        
                        guard let jsonObject = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                            completion(false, "Decoding failed: \(error.localizedDescription)", nil)
                            return
                        }
                        
                        var errorCode = ""
                        if let codeString = jsonObject["error_code"] as? String {
                            errorCode = codeString
                        } else if let codeInt = jsonObject["error_code"] as? Int {
                            errorCode = String(codeInt)
                        }
                        
                        let message = (jsonObject["message"] as? String) ?? ""
                        let lowerMessage = message.lowercased()
                        
                        var parsedSections: [CallLogSection] = []
                        if let dataArray = jsonObject["data"] as? [[String: Any]] {
                            for item in dataArray {
                                do {
                                    let itemData = try JSONSerialization.data(withJSONObject: item)
                                    let section = try JSONDecoder().decode(CallLogSection.self, from: itemData)
                                    parsedSections.append(section)
                                } catch {
                                }
                            }
                        }
                        
                        if parsedSections.count > 0 {
                            completion(true, message, parsedSections)
                        } else if errorCode == "200" || lowerMessage.contains("success") || lowerMessage.contains("no data") {
                            completion(true, message, [])
                        } else {
                            completion(false, message.isEmpty ? "Unknown error" : message, nil)
                        }
                    }
                    
                case .failure(let error):
                    completion(false, error.localizedDescription, nil)
                }
            }
    }



    static func get_video_call_log(uid: String, completion: @escaping (Bool, String, [CallLogSection]?) -> Void) {
        let url = Constant.baseURL + "get_call_log_1"
        let parameters: [String: Any] = ["uid": uid]
        
        
        EnclosureAF.request(url, method: .post, parameters: parameters, encoding: URLEncoding.default)
            .validate(statusCode: 200..<500)
            .responseData { response in
                
                switch response.result {
                case .success(let data):
                    if let rawString = String(data: data, encoding: .utf8) {
                    }
                    
                    do {
                        let decoded = try JSONDecoder().decode(CallLogResponse.self, from: data)
                        let sections = decoded.data
                        let message = decoded.message
                        let lowerMessage = message.lowercased()
                        
                        if sections.count > 0 {
                            completion(true, message, sections)
                        } else if decoded.errorCode == "200" || lowerMessage.contains("success") || lowerMessage.contains("no data") {
                            completion(true, message, [])
                        } else {
                            completion(false, message, nil)
                        }
                    } catch {
                        
                        guard let jsonObject = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                            completion(false, "Decoding failed: \(error.localizedDescription)", nil)
                            return
                        }
                        
                        var errorCode = ""
                        if let codeString = jsonObject["error_code"] as? String {
                            errorCode = codeString
                        } else if let codeInt = jsonObject["error_code"] as? Int {
                            errorCode = String(codeInt)
                        }
                        
                        let message = (jsonObject["message"] as? String) ?? ""
                        let lowerMessage = message.lowercased()
                        
                        var parsedSections: [CallLogSection] = []
                        if let dataArray = jsonObject["data"] as? [[String: Any]] {
                            for item in dataArray {
                                do {
                                    let itemData = try JSONSerialization.data(withJSONObject: item)
                                    let section = try JSONDecoder().decode(CallLogSection.self, from: itemData)
                                    parsedSections.append(section)
                                } catch {
                                }
                            }
                        }
                        
                        if parsedSections.count > 0 {
                            completion(true, message, parsedSections)
                        } else if errorCode == "200" || lowerMessage.contains("success") || lowerMessage.contains("no data") {
                            completion(true, message, [])
                        } else {
                            completion(false, message.isEmpty ? "Unknown error" : message, nil)
                        }
                    }
                    
                case .failure(let error):
                    completion(false, error.localizedDescription, nil)
                }
            }
    }
    
    
    static func getUsersAllContact(uid: String, page: Int = 1, completion: @escaping (Bool, String, [InviteContactModel]?) -> Void) {
        let url = Constant.baseURL + "get_users_all_contact"
        let parameters: [String: Any] = [
            "uid": uid,
            "page_no": page
        ]
        
        
        EnclosureAF.request(url, method: .post, parameters: parameters, encoding: URLEncoding.default)
            .validate(statusCode: 200..<500)
            .responseData { response in
                
                switch response.result {
                case .success(let data):
                    if let rawString = String(data: data, encoding: .utf8) {
                    }
                    
                    do {
                        let decoded = try JSONDecoder().decode(InviteContactResponse.self, from: data)
                        let contacts = decoded.data ?? []
                        let lowerMessage = decoded.message.lowercased()
                        let isSuccess = decoded.errorCode == "200"
                            || lowerMessage.contains("data not found")
                            || lowerMessage.contains("no data")
                            || lowerMessage.contains("success")
                        
                        completion(isSuccess, decoded.message, contacts)
                    } catch {
                        
                        guard
                            let rawString = String(data: data, encoding: .utf8),
                            let jsonData = rawString.data(using: .utf8),
                            let json = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any]
                        else {
                            completion(false, "Decoding failed: \(error.localizedDescription)", nil)
                            return
                        }
                        
                        let message = json["message"] as? String ?? ""
                        let lowerMessage = message.lowercased()
                        let errorCode: String = {
                            if let codeString = json["error_code"] as? String {
                                return codeString
                            }
                            if let codeInt = json["error_code"] as? Int {
                                return String(codeInt)
                            }
                            return ""
                        }()
                        
                        var parsedContacts: [InviteContactModel] = []
                        if let dataArray = json["data"] as? [[String: Any]] {
                            for item in dataArray {
                                do {
                                    let itemData = try JSONSerialization.data(withJSONObject: item)
                                    let contact = try JSONDecoder().decode(InviteContactModel.self, from: itemData)
                                    parsedContacts.append(contact)
                                } catch {
                                }
                            }
                        }
                        
                        let isSuccess = errorCode == "200"
                            || lowerMessage.contains("data not found")
                            || lowerMessage.contains("no data")
                            || lowerMessage.contains("success")
                        
                        completion(isSuccess, message, parsedContacts)
                    }
                    
                case .failure(let error):
                    completion(false, error.localizedDescription, nil)
                }
            }
    }
    
    
    static func searchInviteContacts(uid: String, keyword: String, completion: @escaping (Bool, String, [InviteContactModel]?) -> Void) {
        let url = Constant.baseURL + "search_from_all_contact"
        let parameters: [String: Any] = [
            "uid": uid,
            "srch_keyword": keyword
        ]
        
        
        EnclosureAF.request(url, method: .post, parameters: parameters, encoding: URLEncoding.default)
            .validate(statusCode: 200..<500)
            .responseData { response in
                
                switch response.result {
                case .success(let data):
                    if let rawString = String(data: data, encoding: .utf8) {
                    }
                    
                    do {
                        let decoded = try JSONDecoder().decode(InviteContactResponse.self, from: data)
                        let contacts = decoded.data ?? []
                        let lowerMessage = decoded.message.lowercased()
                        let isSuccess = decoded.errorCode == "200"
                            || lowerMessage.contains("data not found")
                            || lowerMessage.contains("no data")
                            || lowerMessage.contains("success")
                        
                        completion(isSuccess, decoded.message, contacts)
                    } catch {
                        
                        guard
                            let rawString = String(data: data, encoding: .utf8),
                            let jsonData = rawString.data(using: .utf8),
                            let json = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any]
                        else {
                            completion(false, "Decoding failed: \(error.localizedDescription)", nil)
                            return
                        }
                        
                        let message = json["message"] as? String ?? ""
                        let lowerMessage = message.lowercased()
                        let errorCode: String = {
                            if let codeString = json["error_code"] as? String {
                                return codeString
                            }
                            if let codeInt = json["error_code"] as? Int {
                                return String(codeInt)
                            }
                            return ""
                        }()
                        
                        var parsedContacts: [InviteContactModel] = []
                        if let dataArray = json["data"] as? [[String: Any]] {
                            for item in dataArray {
                                do {
                                    let itemData = try JSONSerialization.data(withJSONObject: item)
                                    let contact = try JSONDecoder().decode(InviteContactModel.self, from: itemData)
                                    parsedContacts.append(contact)
                                } catch {
                                }
                            }
                        }
                        
                        let isSuccess = errorCode == "200"
                            || lowerMessage.contains("data not found")
                            || lowerMessage.contains("no data")
                            || lowerMessage.contains("success")
                        
                        completion(isSuccess, message, parsedContacts)
                    }
                    
                case .failure(let error):
                    completion(false, error.localizedDescription, nil)
                }
            }
    }
    
    
    
    // MARK: - Group Calling API (matches Android Webservice.create_group_calling)
    static func create_group_calling(
        uid: String,
        friendId: String,
        invitedFriendList: String,
        date: String,
        startTime: String,
        callingFlag: String,
        endTime: String,
        callType: String,
        completion: @escaping (Bool, String) -> Void
    ) {
        let url = Constant.baseURL + "create_group_calling"
        let parameters: [String: Any] = [
            "uid": uid,
            "friend_id": friendId,
            "invited_friend_list": invitedFriendList,
            "date": date,
            "start_time": startTime,
            "calling_flag": callingFlag,
            "end_time": endTime,
            "call_type": callType
        ]


        EnclosureAF.request(url, method: .post, parameters: parameters, encoding: URLEncoding.default)
            .validate()
            .responseData { response in
                switch response.result {
                case .success(let data):
                    if let raw = String(data: data, encoding: .utf8) {
                    }
                    do {
                        if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
                            var errorCode = ""
                            if let ec = json["error_code"] as? String { errorCode = ec }
                            else if let ec = json["error_code"] as? Int { errorCode = String(ec) }
                            let message = json["message"] as? String ?? ""
                            completion(errorCode == "200", message)
                        } else {
                            completion(false, "Invalid response")
                        }
                    } catch {
                        completion(false, error.localizedDescription)
                    }
                case .failure(let error):
                    completion(false, error.localizedDescription)
                }
            }
    }

    static func get_calling_contact_list(uid: String, completion: @escaping (Bool, String, [CallingContactModel]?) -> Void) {
        let url = Constant.baseURL + "get_calling_contact_list"
        let parameters: [String: Any] = ["uid": uid]
        
        
        EnclosureAF.request(url, method: .post, parameters: parameters, encoding: URLEncoding.default)
            .validate(statusCode: 200..<500)
            .responseData { response in
                
                switch response.result {
                case .success(let data):
                    if let rawString = String(data: data, encoding: .utf8) {
                    }
                    
                    do {
                        let decoded = try JSONDecoder().decode(CallingContactResponse.self, from: data)
                        let contactList = decoded.data ?? []
                        let message = decoded.message.lowercased()
                        
                        
                        // Check if we have data or if error code is 200
                        // Even if error_code is 404 but we have data, return it
                        if contactList.count > 0 {
                            completion(true, "", contactList)
                        } else if decoded.errorCode == "200" {
                            completion(true, "", contactList)
                        } else if message.contains("data not found") || message.contains("no data") || message.contains("no contacts found") {
                            completion(true, "", [])
                        } else {
                            // Still return the data (even if empty) so UI can show empty state
                            completion(true, decoded.message, contactList)
                        }
                    } catch {
                        
                        if let rawString = String(data: data, encoding: .utf8),
                           let jsonData = rawString.data(using: .utf8),
                           let json = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] {
                            
                            // Handle error_code as String or Int
                            var errorCode = ""
                            if let errorCodeStr = json["error_code"] as? String {
                                errorCode = errorCodeStr
                            } else if let errorCodeInt = json["error_code"] as? Int {
                                errorCode = String(errorCodeInt)
                            }
                            
                            let message = json["message"] as? String ?? ""
                            let lowerMessage = message.lowercased()
                            
                            
                            // Always try to parse data array if it exists
                            var parsedContactList: [CallingContactModel] = []
                            if let dataArray = json["data"] as? [[String: Any]] {
                                
                                for item in dataArray {
                                    do {
                                        let itemData = try JSONSerialization.data(withJSONObject: item)
                                        let contactItem = try JSONDecoder().decode(CallingContactModel.self, from: itemData)
                                        parsedContactList.append(contactItem)
                                    } catch {
                                    }
                                }
                                
                            }
                            
                            // If we have data, always return it as success
                            if parsedContactList.count > 0 {
                                completion(true, "", parsedContactList)
                            } else if errorCode == "200" || (lowerMessage == "success" || lowerMessage.contains("success")) {
                                completion(true, "", [])
                            } else if lowerMessage.contains("data not found") || lowerMessage.contains("no data") || lowerMessage.contains("no contacts found") {
                                completion(true, "", [])
                            } else {
                                completion(true, message, [])
                            }
                        } else {
                            completion(false, "Decoding failed: \(error.localizedDescription)", nil)
                        }
                    }
                    
                case .failure(let error):
                    completion(false, error.localizedDescription, nil)
                }
            }
    }
    
    // MARK: - Change Number API (matching Android Webservice.change_number)
    func changeNumber(uid: String, oldPhoneNumber: String, newPhoneNumber: String, completion: @escaping (Result<ChangeNumberResponse, Error>) -> Void) {
        let endpoint = Constant.baseURL + "change_numberrold"
        
        
        // Use multipart form data (matching Android MultipartBody.FORM)
        EnclosureAF.upload(
            multipartFormData: { multipartFormData in
                multipartFormData.append(Data(uid.utf8), withName: "uid")
                multipartFormData.append(Data(oldPhoneNumber.utf8), withName: "mobile_no_old")
                multipartFormData.append(Data(newPhoneNumber.utf8), withName: "mobile_no_new")
            },
            to: endpoint,
            method: .post,
            headers: ["Content-Type": "multipart/form-data"]
        )
        .responseData { response in
            let statusCode = response.response?.statusCode ?? 0
            
            switch response.result {
            case .success(let data):
                if let rawResponse = String(data: data, encoding: .utf8) {
                    
                    // Check if response is HTML (error page)
                    if rawResponse.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<") {
                        
                        // Try to extract error message from HTML
                        var errorMessage = "Server error occurred. Please try again later."
                        
                        // Try multiple patterns to extract error message
                        if let messageRange = rawResponse.range(of: "<p>Message: ") {
                            let afterMessage = String(rawResponse[messageRange.upperBound...])
                            if let endRange = afterMessage.range(of: "</p>") {
                                errorMessage = String(afterMessage[..<endRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                            }
                        } else if let messageRange = rawResponse.range(of: "Message: ") {
                            let afterMessage = String(rawResponse[messageRange.upperBound...])
                            if let endRange = afterMessage.range(of: "</p>") {
                                errorMessage = String(afterMessage[..<endRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                            } else if let endRange = afterMessage.range(of: "<") {
                                errorMessage = String(afterMessage[..<endRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                            }
                        }
                        
                        // If we found a database error, make it more user-friendly
                        if errorMessage.contains("Unknown column") {
                            errorMessage = "Database error: \(errorMessage). Please contact support."
                        }
                        
                        // Return error response with 500 status
                        let errorResponse = ChangeNumberResponse(errorCode: "500", message: errorMessage)
                        completion(.success(errorResponse))
                        return
                    }
                    
                    // Try to find JSON in the response
                    var cleanedData = data
                    if let jsonStart = rawResponse.range(of: "{") {
                        let jsonString = String(rawResponse[jsonStart.lowerBound...])
                        if let jsonData = jsonString.data(using: .utf8) {
                            cleanedData = jsonData
                        }
                    } else {
                        // No JSON found, return error
                        let errorResponse = ChangeNumberResponse(errorCode: String(statusCode), message: "Invalid response from server")
                        completion(.success(errorResponse))
                        return
                    }
                    
                    // Try to decode JSON
                    do {
                        let changeNumberResponse = try JSONDecoder().decode(ChangeNumberResponse.self, from: cleanedData)
                        completion(.success(changeNumberResponse))
                    } catch {
                        // Try to parse raw response manually if JSON decoding fails
                        if let jsonData = rawResponse.data(using: .utf8),
                           let json = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] {
                            var errorCode = ""
                            if let errorCodeString = json["error_code"] as? String {
                                errorCode = errorCodeString
                            } else if let errorCodeInt = json["error_code"] as? Int {
                                errorCode = String(errorCodeInt)
                            }
                            let message = json["message"] as? String ?? "Unknown error"
                            let response = ChangeNumberResponse(errorCode: errorCode, message: message)
                            completion(.success(response))
                        } else {
                            // Return error response instead of throwing
                            let errorResponse = ChangeNumberResponse(errorCode: String(statusCode), message: "Failed to parse server response")
                            completion(.success(errorResponse))
                        }
                    }
                } else {
                    // No valid string data
                    let errorResponse = ChangeNumberResponse(errorCode: String(statusCode), message: "Invalid response data")
                    completion(.success(errorResponse))
                }
                
            case .failure(let error):
                // Convert network error to ChangeNumberResponse
                let errorResponse = ChangeNumberResponse(errorCode: "NETWORK_ERROR", message: error.localizedDescription)
                completion(.success(errorResponse))
            }
        }
    }
    
    // MARK: - Delete Account APIs (matching Android Webservice)
    
    /// Send OTP for delete account (uses send_otp_common endpoint)
    func sendOtpForDelete(mobileNo: String, completion: @escaping (Result<SendOtpResponse, Error>) -> Void) {
        let endpoint = Constant.baseURL + "send_otp_common"
        
        
        EnclosureAF.request(
            endpoint,
            method: .post,
            parameters: ["mobile_no": mobileNo],
            encoding: URLEncoding.default
        )
        .responseData { response in
            let statusCode = response.response?.statusCode ?? 0
            
            switch response.result {
            case .success(let data):
                if let rawResponse = String(data: data, encoding: .utf8) {
                    
                    // Check if response is HTML (error page)
                    if rawResponse.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<") {
                        let errorResponse = SendOtpResponse(errorCode: "500", message: "Server error occurred")
                        completion(.success(errorResponse))
                        return
                    }
                    
                    do {
                        let sendOtpResponse = try JSONDecoder().decode(SendOtpResponse.self, from: data)
                        completion(.success(sendOtpResponse))
                    } catch {
                        // Try manual parsing
                        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                            var errorCode = ""
                            if let errorCodeString = json["error_code"] as? String {
                                errorCode = errorCodeString
                            } else if let errorCodeInt = json["error_code"] as? Int {
                                errorCode = String(errorCodeInt)
                            }
                            let message = json["message"] as? String ?? "Unknown error"
                            let response = SendOtpResponse(errorCode: errorCode, message: message)
                            completion(.success(response))
                        } else {
                            let errorResponse = SendOtpResponse(errorCode: String(statusCode), message: "Failed to parse response")
                            completion(.success(errorResponse))
                        }
                    }
                } else {
                    let errorResponse = SendOtpResponse(errorCode: String(statusCode), message: "Invalid response data")
                    completion(.success(errorResponse))
                }
                
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }
    
    /// Verify OTP for delete account
    func verifyOtpForDelete(uid: String, otp: String, completion: @escaping (Result<ChangeNumberResponse, Error>) -> Void) {
        let endpoint = Constant.baseURL + "verify_otp_common"
        
        
        EnclosureAF.upload(
            multipartFormData: { multipartFormData in
                multipartFormData.append(Data(uid.utf8), withName: "uid")
                multipartFormData.append(Data(otp.utf8), withName: "otp")
            },
            to: endpoint,
            method: .post,
            headers: ["Content-Type": "multipart/form-data"]
        )
        .responseData { response in
            let statusCode = response.response?.statusCode ?? 0
            
            switch response.result {
            case .success(let data):
                if let rawResponse = String(data: data, encoding: .utf8) {
                    
                    // Check if response is HTML (error page)
                    if rawResponse.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<") {
                        let errorResponse = ChangeNumberResponse(errorCode: "500", message: "Server error occurred")
                        completion(.success(errorResponse))
                        return
                    }
                    
                    var cleanedData = data
                    if let jsonStart = rawResponse.range(of: "{") {
                        let jsonString = String(rawResponse[jsonStart.lowerBound...])
                        if let jsonData = jsonString.data(using: .utf8) {
                            cleanedData = jsonData
                        }
                    }
                    
                    do {
                        let verifyResponse = try JSONDecoder().decode(ChangeNumberResponse.self, from: cleanedData)
                        completion(.success(verifyResponse))
                    } catch {
                        if let json = try? JSONSerialization.jsonObject(with: cleanedData) as? [String: Any] {
                            var errorCode = ""
                            if let errorCodeString = json["error_code"] as? String {
                                errorCode = errorCodeString
                            } else if let errorCodeInt = json["error_code"] as? Int {
                                errorCode = String(errorCodeInt)
                            }
                            let message = json["message"] as? String ?? "Unknown error"
                            let response = ChangeNumberResponse(errorCode: errorCode, message: message)
                            completion(.success(response))
                        } else {
                            let errorResponse = ChangeNumberResponse(errorCode: String(statusCode), message: "Failed to parse response")
                            completion(.success(errorResponse))
                        }
                    }
                } else {
                    let errorResponse = ChangeNumberResponse(errorCode: String(statusCode), message: "Invalid response data")
                    completion(.success(errorResponse))
                }
                
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }
    
    /// Delete my account
    func deleteMyAccount(uid: String, completion: @escaping (Result<ChangeNumberResponse, Error>) -> Void) {
        let endpoint = Constant.baseURL + "delete_my_account"
        
        
        EnclosureAF.upload(
            multipartFormData: { multipartFormData in
                multipartFormData.append(Data(uid.utf8), withName: "uid")
            },
            to: endpoint,
            method: .post,
            headers: ["Content-Type": "multipart/form-data"]
        )
        .responseData { response in
            let statusCode = response.response?.statusCode ?? 0
            
            switch response.result {
            case .success(let data):
                if let rawResponse = String(data: data, encoding: .utf8) {
                    
                    // Check if response is HTML (error page)
                    if rawResponse.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<") {
                        let errorResponse = ChangeNumberResponse(errorCode: "500", message: "Server error occurred")
                        completion(.success(errorResponse))
                        return
                    }
                    
                    var cleanedData = data
                    if let jsonStart = rawResponse.range(of: "{") {
                        let jsonString = String(rawResponse[jsonStart.lowerBound...])
                        if let jsonData = jsonString.data(using: .utf8) {
                            cleanedData = jsonData
                        }
                    }
                    
                    do {
                        let deleteResponse = try JSONDecoder().decode(ChangeNumberResponse.self, from: cleanedData)
                        completion(.success(deleteResponse))
                    } catch {
                        if let json = try? JSONSerialization.jsonObject(with: cleanedData) as? [String: Any] {
                            var errorCode = ""
                            if let errorCodeString = json["error_code"] as? String {
                                errorCode = errorCodeString
                            } else if let errorCodeInt = json["error_code"] as? Int {
                                errorCode = String(errorCodeInt)
                            }
                            let message = json["message"] as? String ?? "Unknown error"
                            let response = ChangeNumberResponse(errorCode: errorCode, message: message)
                            completion(.success(response))
                        } else {
                            let errorResponse = ChangeNumberResponse(errorCode: String(statusCode), message: "Failed to parse response")
                            completion(.success(errorResponse))
                        }
                    }
                } else {
                    let errorResponse = ChangeNumberResponse(errorCode: String(statusCode), message: "Invalid response data")
                    completion(.success(errorResponse))
                }
                
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    // Strips any leading non-JSON bytes (e.g. PHP notices) then parses as [String: Any].
    private func parseStoryResponse(_ data: Data?) -> [String: Any]? {
        guard let raw = data.flatMap({ String(data: $0, encoding: .utf8) }),
              !raw.isEmpty,
              let start = raw.range(of: "{"),
              let jsonData = String(raw[start.lowerBound...]).data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any]
        else { return nil }
        return json
    }

    // MARK: - Upload Text Story
    func uploadTextStory(
        textContent: String,
        bgType: String,
        bgColor: String = "",
        gradientStart: String = "",
        gradientMid: String = "",
        gradientEnd: String = "",
        fontIndex: Int = 0,
        completion: @escaping (Bool, String) -> Void
    ) {
        let uid = UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? ""
        guard !uid.isEmpty else { completion(false, "User not logged in"); return }

        var params: [String: String] = [
            "uid": uid,
            "story_type": "text",
            "text_content": textContent,
            "bg_type": bgType,
            "bg_color": bgColor,
            "font_name": "\(fontIndex)",
            "font_index": "\(fontIndex)"
        ]
        if bgType != "solid" {
            params["gradient_start"] = gradientStart
            params["gradient_mid"]   = gradientMid
            params["gradient_end"]   = gradientEnd
        }

        let endpoint = Constant.baseURL + "index.php/Api_Controller/create_story"

        EnclosureAF.request(endpoint, method: .post, parameters: params, encoding: URLEncoding.default)
            .responseData { [weak self] response in
                guard let json = self?.parseStoryResponse(response.data) else {
                    completion(false, "Server error"); return
                }
                let ok = (json["success"] as? String) == "1"
                let msg = json["message"] as? String ?? (ok ? "Story posted!" : "Upload failed")
                completion(ok, msg)
            }
    }

    // MARK: - Upload Media Story
    func uploadMediaStory(assets: [PHAsset], caption: String, progressHandler: ((Double) -> Void)? = nil, completion: @escaping (Bool, String) -> Void) {
        let uid = UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? ""
        guard !uid.isEmpty else { completion(false, "User not logged in"); return }

        let group = DispatchGroup()
        var mediaItems:     [(data: Data, mime: String, name: String)?] = Array(repeating: nil, count: assets.count)
        var thumbnailItems: [(data: Data, mime: String, name: String)?] = Array(repeating: nil, count: assets.count)

        for (i, asset) in assets.enumerated() {
            group.enter()
            if asset.mediaType == .image {
                let opts = PHImageRequestOptions()
                opts.deliveryMode = .highQualityFormat
                opts.isNetworkAccessAllowed = true
                PHImageManager.default().requestImage(
                    for: asset,
                    targetSize: PHImageManagerMaximumSize,
                    contentMode: .default,
                    options: opts
                ) { image, _ in
                    if let image = image, let data = image.scaledForUpload().jpegData(compressionQuality: 0.85) {
                        mediaItems[i] = (data, "image/jpeg", "story_\(i).jpg")
                    }
                    group.leave()
                }
            } else if asset.mediaType == .video {
                let inner = DispatchGroup()

                // Thumbnail frame — must complete before outer group.leave()
                inner.enter()
                let thumbOpts = PHImageRequestOptions()
                thumbOpts.deliveryMode = .highQualityFormat
                thumbOpts.isNetworkAccessAllowed = true
                PHImageManager.default().requestImage(
                    for: asset,
                    targetSize: CGSize(width: 720, height: 1280),
                    contentMode: .aspectFill,
                    options: thumbOpts
                ) { image, _ in
                    if let image = image, let data = image.scaledForUpload().jpegData(compressionQuality: 0.80) {
                        thumbnailItems[i] = (data, "image/jpeg", "story_thumb_\(i).jpg")
                    }
                    inner.leave()
                }

                // Full video export
                inner.enter()
                let videoOpts = PHVideoRequestOptions()
                videoOpts.deliveryMode = .highQualityFormat
                videoOpts.isNetworkAccessAllowed = true
                PHImageManager.default().requestAVAsset(forVideo: asset, options: videoOpts) { avAsset, _, _ in
                    let ts = Int(Date().timeIntervalSince1970)
                    let exportURL = URL(fileURLWithPath: NSTemporaryDirectory())
                        .appendingPathComponent("story_video_\(i)_\(ts).mp4")
                    try? FileManager.default.removeItem(at: exportURL)
                    guard let avAsset = avAsset,
                          let exporter = AVAssetExportSession(asset: avAsset, presetName: AVAssetExportPresetMediumQuality)
                    else { inner.leave(); return }
                    exporter.outputURL      = exportURL
                    exporter.outputFileType = .mp4
                    exporter.exportAsynchronously {
                        if exporter.status == .completed, let data = try? Data(contentsOf: exportURL) {
                            mediaItems[i] = (data, "video/mp4", "story_video_\(i).mp4")
                        } else {
                        }
                        inner.leave()
                    }
                }

                inner.notify(queue: .global()) { group.leave() }
            } else {
                group.leave()
            }
        }

        group.notify(queue: .main) {
            // Build ordered pairs so thumbnail index matches media index
            var orderedMedia:     [(data: Data, mime: String, name: String)] = []
            var orderedThumbnails:[(data: Data, mime: String, name: String)?] = []
            for i in 0..<assets.count {
                guard let m = mediaItems[i] else { continue }
                orderedMedia.append(m)
                orderedThumbnails.append(thumbnailItems[i])
            }

            guard !orderedMedia.isEmpty else {
                completion(false, "Failed to process media files")
                return
            }

            let endpoint = Constant.baseURL + "index.php/Api_Controller/create_story"

            EnclosureAF.upload(multipartFormData: { form in
                form.append(Data(uid.utf8), withName: "uid")
                form.append(Data("media".utf8), withName: "story_type")
                if !caption.isEmpty {
                    form.append(Data(caption.utf8), withName: "caption")
                }
                for item in orderedMedia {
                    form.append(item.data, withName: "media[]", fileName: item.name, mimeType: item.mime)
                }
                // Upload thumbnail alongside video (index-matched)
                for thumb in orderedThumbnails {
                    if let t = thumb {
                        form.append(t.data, withName: "thumbnail[]", fileName: t.name, mimeType: t.mime)
                    } else {
                        // No thumbnail for this slot (image) — send empty placeholder so indices stay aligned
                        form.append(Data(), withName: "thumbnail[]", fileName: "", mimeType: "application/octet-stream")
                    }
                }
            }, to: endpoint, method: .post)
            .uploadProgress { progress in
                progressHandler?(progress.fractionCompleted)
            }
            .responseData { [weak self] response in
                guard let json = self?.parseStoryResponse(response.data) else {
                    completion(false, "Server error"); return
                }
                let ok = (json["success"] as? String) == "1"
                let msg = json["message"] as? String ?? (ok ? "Story posted!" : "Upload failed")
                completion(ok, msg)
            }
        }
    }

    // MARK: - Fetch My Stories
    func fetchMyStories(completion: @escaping ([UserStory]) -> Void) {
        let uid = UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? ""
        guard !uid.isEmpty else { completion([]); return }

        let endpoint = Constant.baseURL + "index.php/Api_Controller/get_stories"
        EnclosureAF.request(endpoint, method: .post, parameters: ["uid": uid], encoding: URLEncoding.default)
            .responseData { [weak self] response in
                guard let json = self?.parseStoryResponse(response.data),
                      (json["success"] as? String) == "1",
                      let data = json["data"] as? [[String: Any]]
                else { completion([]); return }
                completion(data.compactMap { UserStory(dict: $0) })
            }
    }

    // MARK: - Fetch Contact Stories
    func fetchContactStories(completion: @escaping ([ContactStoryGroup]) -> Void) {
        let uid = UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? ""
        guard !uid.isEmpty else { completion([]); return }

        let endpoint = Constant.baseURL + "index.php/Api_Controller/get_contact_stories"
        EnclosureAF.request(endpoint, method: .post, parameters: ["uid": uid], encoding: URLEncoding.default)
            .responseData { [weak self] response in
                guard let json = self?.parseStoryResponse(response.data),
                      (json["success"] as? String) == "1",
                      let data = json["data"] as? [[String: Any]]
                else { completion([]); return }
                completion(data.compactMap { ContactStoryGroup(dict: $0) })
            }
    }

    // MARK: - Delete Story
    func deleteMyStory(storyId: String, completion: @escaping (Bool) -> Void) {
        let uid = UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? ""
        guard !uid.isEmpty else { completion(false); return }

        let endpoint = Constant.baseURL + "index.php/Api_Controller/delete_story"
        EnclosureAF.request(endpoint, method: .post,
                   parameters: ["uid": uid, "story_id": storyId],
                   encoding: URLEncoding.default)
            .responseData { [weak self] response in
                guard let json = self?.parseStoryResponse(response.data) else {
                    completion(false); return
                }
                completion((json["success"] as? String) == "1")
            }
    }

    // MARK: - Mark Story Seen
    // Call this once per story after the viewer actually watches it (1 second rule).
    // Deduplication is handled server-side — safe to call multiple times.
    func markStorySeen(storyId: String) {
        let viewerUid = UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? ""
        guard !viewerUid.isEmpty, !storyId.isEmpty else { return }

        let endpoint = Constant.baseURL + "index.php/Api_Controller/mark_story_seen"
        EnclosureAF.request(endpoint, method: .post,
                   parameters: ["viewer_uid": viewerUid, "story_id": storyId],
                   encoding: URLEncoding.default)
            .responseData { _ in } // fire-and-forget
    }

    // MARK: - Get Story Viewers
    // Returns full viewer list for a story owned by the current user.
    func fetchStoryViewers(storyId: String, completion: @escaping ([[String: Any]]) -> Void) {
        let uid = UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? ""
        guard !uid.isEmpty, !storyId.isEmpty else { completion([]); return }

        let endpoint = Constant.baseURL + "index.php/Api_Controller/get_story_viewers"
        EnclosureAF.request(endpoint, method: .post,
                   parameters: ["uid": uid, "story_id": storyId],
                   encoding: URLEncoding.default)
            .responseData { [weak self] response in
                guard let json = self?.parseStoryResponse(response.data),
                      (json["success"] as? String) == "1",
                      let data = json["data"] as? [[String: Any]]
                else { completion([]); return }
                completion(data)
            }
    }

    // MARK: - Story Privacy

    struct StoryPrivacySettings {
        var visibilityType: String      // "my_contacts" | "only_share_with"
        var shareWithUids: [String]
        var neverShareUids: [String]
    }

    func fetchStoryPrivacy(completion: @escaping (StoryPrivacySettings) -> Void) {
        let uid = UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? ""
        guard !uid.isEmpty else {
            completion(StoryPrivacySettings(visibilityType: "my_contacts", shareWithUids: [], neverShareUids: []))
            return
        }
        let endpoint = Constant.baseURL + "index.php/Api_Controller/get_story_privacy"
        EnclosureAF.request(endpoint, method: .post, parameters: ["uid": uid], encoding: URLEncoding.default)
            .responseData { [weak self] response in
                let rawBody = response.data.flatMap { String(data: $0, encoding: .utf8) } ?? "(nil)"
                guard let json = self?.parseStoryResponse(response.data),
                      (json["success"] as? String) == "1"
                else {
                    completion(StoryPrivacySettings(visibilityType: "my_contacts", shareWithUids: [], neverShareUids: []))
                    return
                }
                let visType    = json["visibility_type"]  as? String   ?? "my_contacts"
                // PHP may encode numeric UIDs as Int — normalise to [String]
                func toStringArray(_ val: Any?) -> [String] {
                    if let arr = val as? [String]  { return arr }
                    if let arr = val as? [Int]     { return arr.map { String($0) } }
                    if let arr = val as? [Any]     { return arr.map { "\($0)" } }
                    return []
                }
                let shareWith  = toStringArray(json["share_with_uids"])
                let neverShare = toStringArray(json["never_share_uids"])
                completion(StoryPrivacySettings(visibilityType: visType,
                                                shareWithUids: shareWith,
                                                neverShareUids: neverShare))
            }
    }

    func saveStoryPrivacy(visibilityType: String,
                          shareWithUids: [String],
                          neverShareUids: [String],
                          completion: @escaping (Bool) -> Void) {
        let uid = UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? ""
        guard !uid.isEmpty else { completion(false); return }

        let endpoint = Constant.baseURL + "index.php/Api_Controller/save_story_privacy"

        // Encode uid arrays as JSON strings so URLEncoding handles them cleanly
        let shareJSON  = (try? JSONSerialization.data(withJSONObject: shareWithUids))
                            .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        let neverJSON  = (try? JSONSerialization.data(withJSONObject: neverShareUids))
                            .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"

        let params: [String: String] = [
            "uid":              uid,
            "visibility_type":  visibilityType,
            "share_with_uids":  shareJSON,
            "never_share_uids": neverJSON,
        ]
        EnclosureAF.request(endpoint, method: .post, parameters: params, encoding: URLEncoding.default)
            .responseData { [weak self] response in
                let rawBody = response.data.flatMap { String(data: $0, encoding: .utf8) } ?? "(nil)"
                guard let json = self?.parseStoryResponse(response.data) else {
                    completion(false); return
                }
                let ok = (json["success"] as? String) == "1"
                completion(ok)
            }
    }

    // MARK: - Story Reply

    struct StoryReply: Identifiable {
        let id: String
        let uid: String
        let name: String
        let photo: String
        let message: String
        let createdAt: String
        let parentId: String?   // nil / "0" = top-level comment
        var likesCount: Int
        var isLiked: Bool

        var isTopLevel: Bool { parentId == nil || parentId == "0" }

        var photoURL: URL? {
            guard !photo.isEmpty else { return nil }
            let full = photo.hasPrefix("http") ? photo : Constant.baseURL + photo
            return URL(string: full)
        }

        var relativeTime: String {
            let fmt = DateFormatter()
            fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
            guard let date = fmt.date(from: createdAt) else { return "" }
            let diff = Int(Date().timeIntervalSince(date))
            switch diff {
            case ..<60:          return "just now"
            case 60..<3600:      return "\(diff/60)m ago"
            case 3600..<86400:   return "\(diff/3600)h ago"
            case 86400..<604800: return "\(diff/86400)d ago"
            default:             return "\(diff/604800)w ago"
            }
        }
    }

    private func parseReply(_ d: [String: Any]) -> StoryReply? {
        guard let id  = d["id"]  as? String ?? (d["id"]  as? Int).map(String.init),
              let uid = d["uid"] as? String ?? (d["uid"] as? Int).map(String.init),
              let msg = d["message"] as? String else { return nil }
        let parentRaw = d["parent_id"] as? String ?? (d["parent_id"] as? Int).map(String.init)
        let likes = d["likes_count"] as? Int ?? (d["likes_count"] as? String).flatMap(Int.init) ?? 0
        let liked = (d["is_liked"] as? Int ?? (d["is_liked"] as? String).flatMap(Int.init) ?? 0) == 1
        return StoryReply(
            id: id, uid: uid,
            name: d["full_name"] as? String ?? "Unknown",
            photo: d["photo"] as? String ?? "",
            message: msg,
            createdAt: d["created_at"] as? String ?? "",
            parentId: parentRaw,
            likesCount: likes,
            isLiked: liked
        )
    }

    func fetchStoryReplies(storyId: String, completion: @escaping ([StoryReply]) -> Void) {
        let viewerUid = UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? ""
        let endpoint = Constant.baseURL + "index.php/Api_Controller/get_story_replies"
        EnclosureAF.request(endpoint, method: .post,
                   parameters: ["story_id": storyId, "viewer_uid": viewerUid],
                   encoding: URLEncoding.default)
            .responseData { [weak self] response in
                let status = response.response?.statusCode ?? -1
                let raw = response.data.flatMap { String(data: $0, encoding: .utf8) } ?? "(nil)"
                guard let self, let json = self.parseStoryResponse(response.data),
                      (json["success"] as? String) == "1",
                      let data = json["data"] as? [[String: Any]] else {
                    completion([]); return
                }
                completion(data.compactMap { self.parseReply($0) })
            }
    }

    func postStoryReply(storyId: String, message: String, parentReplyId: String? = nil,
                        completion: @escaping (StoryReply?) -> Void) {
        let uid = UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? ""
        guard !uid.isEmpty else {
            completion(nil); return
        }
        let endpoint = Constant.baseURL + "index.php/Api_Controller/post_story_reply"
        var params: [String: String] = ["uid": uid, "story_id": storyId, "message": message]
        if let pid = parentReplyId { params["parent_id"] = pid }
        EnclosureAF.request(endpoint, method: .post, parameters: params, encoding: URLEncoding.default)
            .responseData { [weak self] response in
                let status = response.response?.statusCode ?? -1
                let raw = response.data.flatMap { String(data: $0, encoding: .utf8) } ?? "(nil)"
                if let err = response.error { print("🔴 [postStoryReply] network error: \(err)") }
                guard let self,
                      let json = self.parseStoryResponse(response.data),
                      (json["success"] as? String) == "1",
                      let d = json["reply"] as? [String: Any],
                      let reply = self.parseReply(d) else {
                    completion(nil); return
                }
                completion(reply)
            }
    }

    func toggleReplyLike(replyId: String, completion: @escaping (Bool, Int) -> Void) {
        let uid = UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? ""
        guard !uid.isEmpty else { return }
        let endpoint = Constant.baseURL + "index.php/Api_Controller/toggle_reply_like"
        EnclosureAF.request(endpoint, method: .post,
                   parameters: ["uid": uid, "reply_id": replyId],
                   encoding: URLEncoding.default)
            .responseData { [weak self] response in
                let status = response.response?.statusCode ?? -1
                let raw = response.data.flatMap { String(data: $0, encoding: .utf8) } ?? "(nil)"
                guard let json = self?.parseStoryResponse(response.data),
                      (json["success"] as? String) == "1" else { return }
                let liked = json["liked"] as? Bool ?? false
                let count = json["likes_count"] as? Int ?? 0
                completion(liked, count)
            }
    }

    // MARK: - Story Like

    struct StoryLikeStatus {
        var liked: Bool
        var likesCount: Int
    }

    func getStoryLikeStatus(storyId: String, completion: @escaping (StoryLikeStatus) -> Void) {
        let uid = UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? ""
        guard !uid.isEmpty else { completion(StoryLikeStatus(liked: false, likesCount: 0)); return }
        let endpoint = Constant.baseURL + "index.php/Api_Controller/get_story_like_status"
        EnclosureAF.request(endpoint, method: .post,
                   parameters: ["uid": uid, "story_id": storyId],
                   encoding: URLEncoding.default)
            .responseData { [weak self] response in
                guard let json = self?.parseStoryResponse(response.data),
                      (json["success"] as? String) == "1" else {
                    completion(StoryLikeStatus(liked: false, likesCount: 0)); return
                }
                let liked = json["liked"] as? Bool ?? false
                let count = json["likes_count"] as? Int ?? 0
                completion(StoryLikeStatus(liked: liked, likesCount: count))
            }
    }

    func fetchStoryLikes(storyId: String, completion: @escaping ([[String: Any]]) -> Void) {
        let endpoint = Constant.baseURL + "index.php/Api_Controller/get_story_likes"
        EnclosureAF.request(endpoint, method: .post,
                   parameters: ["story_id": storyId],
                   encoding: URLEncoding.default)
            .responseData { [weak self] response in
                let status = response.response?.statusCode ?? -1
                let raw = response.data.flatMap { String(data: $0, encoding: .utf8) } ?? "(nil)"
                if let err = response.error { print("🔴 [fetchStoryLikes] network error: \(err)") }
                guard let json = self?.parseStoryResponse(response.data),
                      (json["success"] as? String) == "1",
                      let data = json["data"] as? [[String: Any]] else {
                    completion([]); return
                }
                completion(data)
            }
    }

    // MARK: - Advertisement API

    func fetchAdvertisements(uid: String, country: String, completion: @escaping ([AdData]) -> Void) {
        let endpoint = Constant.baseURL + "get_advertisements"
        let params: [String: String] = ["uid": uid, "country": country]
        EnclosureAF.request(endpoint, method: .post, parameters: params, encoding: URLEncoding.default)
            .responseData { [weak self] response in
                guard let json = self?.parseStoryResponse(response.data),
                      (json["success"] as? String) == "1",
                      let adsRaw = json["ads"] as? [[String: Any]]
                else { completion([]); return }
                completion(adsRaw.compactMap { AdData(dict: $0) })
            }
    }

    func fetchMyAdvertisements(uid: String, completion: @escaping ([AdData]) -> Void) {
        let endpoint = Constant.baseURL + "get_my_advertisements"
        EnclosureAF.request(endpoint, method: .post, parameters: ["uid": uid], encoding: URLEncoding.default)
            .responseData { [weak self] response in
                guard let json = self?.parseStoryResponse(response.data),
                      (json["success"] as? String) == "1",
                      let adsRaw = json["ads"] as? [[String: Any]]
                else { completion([]); return }
                completion(adsRaw.compactMap { AdData(dict: $0) })
            }
    }

    func recordAdImpression(uid: String, adId: String) {
        let endpoint = Constant.baseURL + "record_ad_impression"
        EnclosureAF.request(endpoint, method: .post,
                   parameters: ["uid": uid, "ad_id": adId],
                   encoding: URLEncoding.default)
            .responseData { _ in }  // fire-and-forget
    }

    func deleteAdvertisement(adId: String, completion: @escaping (Bool) -> Void) {
        let endpoint = Constant.baseURL + "delete_advertisement"
        EnclosureAF.request(endpoint, method: .post, parameters: ["ad_id": adId], encoding: URLEncoding.default)
            .responseData { [weak self] response in
                let ok = (self?.parseStoryResponse(response.data)?["success"] as? String) == "1"
                completion(ok)
            }
    }

    func postAdvertisement(uid: String, country: String, category: String,
                           title: String, description: String, link: String,
                           budget: String, duration: String, states: String,
                           orderId: String,
                           mediaData: [Data] = [],
                           completion: @escaping (Bool, String) -> Void) {
        let endpoint = Constant.baseURL + "post_advertise"

        EnclosureAF.upload(multipartFormData: { form in
            for (key, val) in [
                "uid": uid, "country": country, "category": category,
                "title": title, "description": description, "link": link,
                "budget": budget, "duration": duration, "states": states,
                // the server posts the ad only against this paid order (exactly budget x duration, once)
                "order_id": orderId
            ] {
                if let d = val.data(using: .utf8) { form.append(d, withName: key) }
            }
            for (i, data) in mediaData.enumerated() {
                form.append(data, withName: "media[]",
                            fileName: "ad_\(uid)_\(i).jpg",
                            mimeType: "image/jpeg")
            }
        }, to: endpoint)
        .responseData { [weak self] response in
            let json = self?.parseStoryResponse(response.data)
            let ok   = (json?["success"] as? String) == "1"
            let msg  = json?["message"] as? String ?? (ok ? "Ad posted!" : "Failed to post ad.")
            completion(ok, msg)
        }
    }

    // MARK: - Cashfree Order API

    func createCashfreeOrder(uid: String, amount: Double, currency: String,
                              customerPhone: String,
                              completion: @escaping (Bool, String, String) -> Void) {
        let endpoint = Constant.baseURL + "create_cashfree_order"
        let params: [String: String] = [
            "uid": uid,
            "amount": String(format: "%.2f", amount),
            "currency": currency,
            "customer_phone": customerPhone
        ]
        EnclosureAF.request(endpoint, method: .post, parameters: params, encoding: URLEncoding.default)
            .responseData { [weak self] response in
                let raw = response.data.flatMap { String(data: $0, encoding: .utf8) } ?? "(nil)"
                let status = response.response?.statusCode ?? -1
                guard let json = self?.parseStoryResponse(response.data),
                      (json["success"] as? String) == "1",
                      let sessionId = json["payment_session_id"] as? String,
                      let orderId   = json["order_id"] as? String
                else { completion(false, "", ""); return }
                completion(true, sessionId, orderId)
            }
    }

    func getPremiumStatus(uid: String, completion: @escaping (_ unlocked: Bool, _ expiryTimestamp: Double) -> Void) {
        let endpoint = Constant.baseURL + "get_premium_status"
        EnclosureAF.request(endpoint, method: .post, parameters: ["uid": uid], encoding: URLEncoding.default)
            .responseData { [weak self] response in
                let rawString = response.data.flatMap { String(data: $0, encoding: .utf8) } ?? "nil"
                guard let json = self?.parseStoryResponse(response.data),
                      (json["success"] as? String) == "1" else {
                    completion(false, 0)
                    return
                }
                let unlocked = json["premium_unlocked"] as? Bool ?? false
                let expiry   = json["expiry_timestamp"] as? Double ?? 0
                completion(unlocked, expiry)
            }
    }

    func verifyPaymentAndSavePremium(uid: String, orderId: String, completion: @escaping (_ success: Bool, _ expiryTimestamp: Double) -> Void) {
        let endpoint = Constant.baseURL + "verify_payment"
        let params: [String: String] = ["uid": uid, "order_id": orderId]
        EnclosureAF.request(endpoint, method: .post, parameters: params, encoding: URLEncoding.default)
            .responseData { [weak self] response in
                guard let json = self?.parseStoryResponse(response.data),
                      (json["success"] as? String) == "1" else {
                    completion(false, 0)
                    return
                }
                let expiry = json["expiry_timestamp"] as? Double ?? 0
                completion(true, expiry)
            }
    }

    func verifyCashfreePayment(orderId: String, completion: @escaping (Bool) -> Void) {
        // Route to IPG verify if order was created via IPG
        let isIPG = orderId.hasPrefix("ENCIPG_")
        let endpoint = Constant.baseURL + (isIPG ? "verify_cashfree_ipg_payment" : "verify_cashfree_payment")
        EnclosureAF.request(endpoint, method: .post,
                   parameters: ["order_id": orderId],
                   encoding: URLEncoding.default)
            .responseData { [weak self] response in
                let ok = (self?.parseStoryResponse(response.data)?["success"] as? String) == "1"
                completion(ok)
            }
    }

    /// Plans and prices for this user's country (the server decides the price). nil on failure.
    func getPremiumPlans(uid: String, completion: @escaping ([String: Any]?) -> Void) {
        let endpoint = Constant.baseURL + "get_premium_plans"
        EnclosureAF.request(endpoint, method: .post, parameters: ["uid": uid], encoding: URLEncoding.default)
            .responseData { [weak self] response in
                guard let json = self?.parseStoryResponse(response.data),
                      (json["success"] as? String) == "1",
                      json["plans"] is [[String: Any]] else { completion(nil); return }
                completion(json)
            }
    }

    /// Cashfree order for a premium plan id (m1, m3, m6, y1). Amount and currency come from the server.
    func createPremiumOrder(uid: String, plan: String,
                            completion: @escaping (_ ok: Bool, _ sessionId: String, _ orderId: String, _ cfEnv: String) -> Void) {
        let endpoint = Constant.baseURL + "create_premium_order"
        EnclosureAF.request(endpoint, method: .post, parameters: ["uid": uid, "plan": plan], encoding: URLEncoding.default)
            .responseData { [weak self] response in
                guard let json = self?.parseStoryResponse(response.data),
                      (json["success"] as? String) == "1",
                      let sessionId = json["payment_session_id"] as? String,
                      let orderId = json["order_id"] as? String
                else { completion(false, "", "", ""); return }
                completion(true, sessionId, orderId, json["cf_env"] as? String ?? "SANDBOX")
            }
    }

    func createCashfreeIPGOrder(uid: String, amount: Double, currency: String,
                                customerPhone: String, customerEmail: String,
                                completion: @escaping (Bool, String, String) -> Void) {
        let endpoint = Constant.baseURL + "create_cashfree_ipg_order"
        let params: [String: String] = [
            "uid": uid,
            "amount": String(format: "%.2f", amount),
            "currency": currency,
            "customer_phone": customerPhone,
            "customer_email": customerEmail
        ]
        EnclosureAF.request(endpoint, method: .post, parameters: params, encoding: URLEncoding.default)
            .responseData { [weak self] response in
                let raw = response.data.flatMap { String(data: $0, encoding: .utf8) } ?? "(nil)"
                let status = response.response?.statusCode ?? -1
                guard let json = self?.parseStoryResponse(response.data),
                      (json["success"] as? String) == "1",
                      let sessionId = json["payment_session_id"] as? String,
                      let orderId   = json["order_id"] as? String
                else { completion(false, "", ""); return }
                completion(true, sessionId, orderId)
            }
    }

    func createCashfreePremiumSubscription(uid: String, phone: String,
                                           completion: @escaping (Bool, String, String, String) -> Void) {
        let endpoint = Constant.baseURL + "create_cashfree_premium_subscription"
        EnclosureAF.request(endpoint, method: .post,
                   parameters: ["uid": uid, "customer_phone": phone],
                   encoding: URLEncoding.default)
            .responseData { [weak self] response in
                let raw = response.data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                guard let json = self?.parseStoryResponse(response.data) else {
                    completion(false, "", "", "Server error. Please try again."); return
                }
                let serverMsg = json["message"] as? String ?? ""
                guard (json["success"] as? String) == "1",
                      let subId    = json["subscription_id"] as? String,
                      let authLink = json["auth_link"] as? String
                else {
                    let errMsg = serverMsg.isEmpty ? "Could not start subscription. Please try again." : serverMsg
                    completion(false, "", "", errMsg); return
                }
                completion(true, subId, authLink, "")
            }
    }

    func getCashfreeSubscriptionStatus(subscriptionId: String,
                                       completion: @escaping (Bool, String) -> Void) {
        let endpoint = Constant.baseURL + "get_cashfree_subscription_status"
        EnclosureAF.request(endpoint, method: .post,
                   parameters: ["subscription_id": subscriptionId],
                   encoding: URLEncoding.default)
            .responseData { [weak self] response in
                guard let json = self?.parseStoryResponse(response.data),
                      (json["success"] as? String) == "1",
                      let status = json["status"] as? String
                else { completion(false, "UNKNOWN"); return }
                completion(true, status)
            }
    }

    func toggleStoryLike(storyId: String, completion: @escaping (StoryLikeStatus) -> Void) {
        let uid = UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? ""
        guard !uid.isEmpty else { completion(StoryLikeStatus(liked: false, likesCount: 0)); return }
        let endpoint = Constant.baseURL + "index.php/Api_Controller/toggle_story_like"
        EnclosureAF.request(endpoint, method: .post,
                   parameters: ["uid": uid, "story_id": storyId],
                   encoding: URLEncoding.default)
            .responseData { [weak self] response in
                let status = response.response?.statusCode ?? -1
                let raw = response.data.flatMap { String(data: $0, encoding: .utf8) } ?? "(nil)"
                guard let json = self?.parseStoryResponse(response.data),
                      (json["success"] as? String) == "1" else {
                    completion(StoryLikeStatus(liked: false, likesCount: 0)); return
                }
                let liked = json["liked"] as? Bool ?? false
                let count = json["likes_count"] as? Int ?? 0
                completion(StoryLikeStatus(liked: liked, likesCount: count))
            }
    }
}

// MARK: - Send OTP Response Model
struct SendOtpResponse: Codable {
    let errorCode: String
    let message: String?
    
    enum CodingKeys: String, CodingKey {
        case error_code
        case message
    }
    
    init(errorCode: String, message: String?) {
        self.errorCode = errorCode
        self.message = message
    }
    
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        
        if let errorCodeString = try? container.decode(String.self, forKey: .error_code) {
            self.errorCode = errorCodeString
        } else if let errorCodeInt = try? container.decode(Int.self, forKey: .error_code) {
            self.errorCode = String(errorCodeInt)
        } else {
            self.errorCode = ""
        }
        
        self.message = try? container.decode(String.self, forKey: .message)
    }
    
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(errorCode, forKey: .error_code)
        try container.encodeIfPresent(message, forKey: .message)
    }
}

// MARK: - Change Number Response Model
struct ChangeNumberResponse: Codable {
    let errorCode: String
    let message: String?
    
    enum CodingKeys: String, CodingKey {
        case error_code
        case message
    }
    
    init(errorCode: String, message: String?) {
        self.errorCode = errorCode
        self.message = message
    }
    
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        
        if let errorCodeString = try? container.decode(String.self, forKey: .error_code) {
            self.errorCode = errorCodeString
        } else if let errorCodeInt = try? container.decode(Int.self, forKey: .error_code) {
            self.errorCode = String(errorCodeInt)
        } else {
            self.errorCode = ""
        }
        
        self.message = try? container.decode(String.self, forKey: .message)
    }
    
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(errorCode, forKey: .error_code)
        try container.encodeIfPresent(message, forKey: .message)
    }
}

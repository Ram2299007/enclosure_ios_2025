//
//  MessageUploadService.swift
//  Enclosure
//
//  Created for message upload service matching Android MessageUploadService.java
//

import Foundation
import Alamofire
import Security
import CommonCrypto

class MessageUploadService {
    static let shared = MessageUploadService()
    
    private let CREATE_INDIVIDUAL_CHATTING = Constant.baseURL + "create_individual_chatting"
    private let CREATE_GROUP_CHATTING = Constant.baseURL + "create_group_chatting"
    
    private init() {}
    
    // MARK: - Upload Message (matching Android uploadToServer)
    func uploadMessage(
        model: ChatMessage,
        filePath: String? = nil,
        userFTokenKey: String,
        deviceType: String? = nil,
        completion: @escaping (Bool, String?) -> Void
    ) {
        // Use value from API (get_user_active_chat_list my_device_type / verify_otp / get_profile "1"|"2") only; do not send static "2"
        let senderDeviceType = deviceType ?? UserDefaults.standard.string(forKey: Constant.DEVICE_TYPE_KEY) ?? ""
        print("📤 MessageUploadService: Starting upload for modelId=\(model.id)")
        
        // Check if selectionBunch has URLs (indicating pre-uploaded files)
        let selectionBunchPreUploaded = model.selectionBunch != nil && !(model.selectionBunch?.isEmpty ?? true)
        
        if selectionBunchPreUploaded {
            // Check if any selectionBunch item has a URL
            var hasUrls = false
            for bunch in model.selectionBunch ?? [] {
                if !bunch.imgUrl.isEmpty {
                    hasUrls = true
                    print("📤 Found URL in selectionBunch: \(bunch.imgUrl)")
                    break
                }
            }
        }
        
        // Build multipart form data (matching Android MultipartBody.Builder)
        EnclosureAF.upload(
            multipartFormData: { form in
                let multipartFormData = MetaOnlyForm(form: form)
                // Required fields (matching Android builder.addFormDataPart)
                multipartFormData.append(Data(model.uid.utf8), withName: "uid")
                multipartFormData.append(Data(model.receiverId.utf8), withName: "friend_id")
                multipartFormData.append(Data(), withName: "message")   // E2E: text and shared contacts go only sealed through the inbox
                multipartFormData.append(Data((model.userName ?? "").utf8), withName: "user_name")
                multipartFormData.append(Data("1".utf8), withName: "notification")
                multipartFormData.append(Data(model.dataType.utf8), withName: "dataType")
                multipartFormData.append(Data(model.id.utf8), withName: "model_id")
                multipartFormData.append(Data(model.time.utf8), withName: "sent_time")
                multipartFormData.append(Data((model.fileExtension ?? "").utf8), withName: "extension")
                multipartFormData.append(Data(), withName: "name")
                multipartFormData.append(Data(), withName: "phone")
                multipartFormData.append(Data((model.micPhoto ?? "").utf8), withName: "micPhoto")
                multipartFormData.append(Data((model.miceTiming ?? "").utf8), withName: "miceTiming")
                multipartFormData.append(Data((model.caption ?? "").utf8), withName: "caption")
                multipartFormData.append(Data((model.selectionCount ?? "1").utf8), withName: "selection_count")
                multipartFormData.append(Data(userFTokenKey.utf8), withName: "fTokenKey")
                
                // Handle upload_docs (matching Android logic)
                if model.dataType == Constant.Text || model.dataType == Constant.contact {
                    multipartFormData.append(Data("".utf8), withName: "upload_docs")
                } else if !model.document.isEmpty {
                    // File exists in Firebase Storage, send the URL
                    print("📤 File exists, sending Firebase URL for upload_docs: \(MediaCrypto.stripKey(model.document))")
                    multipartFormData.append(Data(model.document.utf8), withName: "upload_docs")
                } else if let filePath = filePath, !filePath.isEmpty, !selectionBunchPreUploaded {
                    // File does not exist, upload the local file
                    let fileURL = URL(fileURLWithPath: filePath)
                    if FileManager.default.fileExists(atPath: filePath) {
                        let fileSize = (try? FileManager.default.attributesOfItem(atPath: filePath)[.size] as? Int64) ?? 0
                        if fileSize <= 200 * 1024 * 1024 { // 200MB limit
                            // Get mime type inline (avoiding closure capture issue)
                            let fileExtension = (filePath as NSString).pathExtension.lowercased()
                            let mimeType: String?
                            switch fileExtension {
                            case "jpg", "jpeg":
                                mimeType = "image/jpeg"
                            case "png":
                                mimeType = "image/png"
                            case "mp4":
                                mimeType = "video/mp4"
                            case "pdf":
                                mimeType = "application/pdf"
                            case "mp3":
                                mimeType = "audio/mpeg"
                            default:
                                mimeType = nil
                            }
                            
                            multipartFormData.append(
                                fileURL,
                                withName: "upload_docs",
                                fileName: fileURL.lastPathComponent,
                                mimeType: mimeType ?? "application/octet-stream"
                            )
                            print("📤 Uploading local file for upload_docs: \(filePath)")
                        } else {
                            print("🚫 File exceeds 200MB: \(filePath)")
                            multipartFormData.append(Data("".utf8), withName: "upload_docs")
                        }
                    } else {
                        print("🚫 File does not exist: \(filePath)")
                        multipartFormData.append(Data("".utf8), withName: "upload_docs")
                    }
                } else {
                    print("⚠️ No file to upload and no Firebase URL available")
                    multipartFormData.append(Data("".utf8), withName: "upload_docs")
                }
            },
            to: CREATE_INDIVIDUAL_CHATTING,
            method: .post
        ).responseJSON { response in
            switch response.result {
            case .success(let value):
                print("📩 Server response: \(value)")
                
                guard let json = value as? [String: Any] else {
                    print("🚫 Invalid JSON response")
                    completion(false, "Invalid response format")
                    return
                }
                
                // Handle error_code as either Int or String (matching Android)
                let errorCode: Int
                if let errorCodeInt = json["error_code"] as? Int {
                    errorCode = errorCodeInt
                } else if let errorCodeString = json["error_code"] as? String,
                          let errorCodeInt = Int(errorCodeString) {
                    errorCode = errorCodeInt
                } else {
                    print("🚫 Invalid error_code in response")
                    completion(false, "Invalid response format")
                    return
                }
                
                if errorCode == 200 {
                    // Success - update Firebase Realtime Database
                    if let data = json["data"] as? [String: Any] {
                        self.updateFirebaseDatabase(model: model) { success in
                            if success {
                                // Get receiver's FCM token and device_type from cache (populated when user opens ChattingScreen from chatView or from get_user_active_chat_list)
                                ChatCacheManager.shared.getFCMToken(for: model.receiverId) { receiverFCMToken in
                                    let finalReceiverFCMToken = receiverFCMToken ?? userFTokenKey
                                    ChatCacheManager.shared.getDeviceType(for: model.receiverId) { receiverDeviceType in
                                        print("🔑 [SEND_NOTIFICATION_API] Receiver FCM token from database: \(receiverFCMToken != nil ? "Found" : "Not found")")
                                        if let token = receiverFCMToken {
                                            print("🔑 [SEND_NOTIFICATION_API] Receiver token: \(token.prefix(50))...")
                                        } else {
                                            print("⚠️ [SEND_NOTIFICATION_API] Using fallback token: \(userFTokenKey.prefix(50))...")
                                        }
                                        if let rdt = receiverDeviceType {
                                            print("[NOTIF_RECEIVER_DEVICE] from_cache receiver_uid=\(model.receiverId) device_type=\(rdt)")
                                        }
                                        if !finalReceiverFCMToken.isEmpty {
                                            self.sendPushNotificationIfNeeded(
                                                model: model,
                                                userFTokenKey: finalReceiverFCMToken,
                                                deviceType: senderDeviceType,
                                                receiverDeviceType: receiverDeviceType
                                            )
                                        }
                                    }
                                }
                                completion(true, nil)
                            } else {
                                completion(false, "Firebase update failed")
                            }
                        }
                    } else {
                        completion(true, nil) // API success but no data
                    }
                } else if errorCode == 205 {
                    let errorMessage = json["message"] as? String ?? "Unknown error"
                    print("🚫 Server error 205: \(errorMessage)")
                    completion(false, errorMessage)
                } else if errorCode == 403 {   // the other person's daily message limit: not sent
                    let errorMessage = json["message"] as? String ?? ""
                    MessageLimit.notSent(model, serverMessage: errorMessage)
                    completion(false, errorMessage)
                } else {
                    let errorMessage = json["message"] as? String ?? "Unknown error"
                    print("🚫 Server error: \(errorMessage)")
                    Constant.showToast(message: errorMessage)
                    completion(false, errorMessage)
                }
                
            case .failure(let error):
                print("🚫 Network error: \(error.localizedDescription)")
                completion(false, error.localizedDescription)
            }
        }
    }
    
    // MARK: - Upload Group Message (matching Android GroupMessageUploadService)
    func uploadGroupMessage(
        model: GroupChatMessage,
        filePath: String? = nil,
        userFTokenKey: String,
        deviceType: String? = nil,
        completion: @escaping (Bool, String?) -> Void
    ) {
        let senderDeviceType = deviceType ?? UserDefaults.standard.string(forKey: Constant.DEVICE_TYPE_KEY) ?? ""
        print("📤 MessageUploadService: Starting group upload for modelId=\(model.id)")
        
        // Check if selectionBunch has URLs (indicating pre-uploaded files)
        let selectionBunchPreUploaded = model.selectionBunch != nil && !(model.selectionBunch?.isEmpty ?? true)
        
        if selectionBunchPreUploaded {
            // Check if any selectionBunch item has a URL
            var hasUrls = false
            for bunch in model.selectionBunch ?? [] {
                if !bunch.imgUrl.isEmpty {
                    hasUrls = true
                    print("📤 Found URL in selectionBunch: \(bunch.imgUrl)")
                    break
                }
            }
        }
        
        // Build multipart form data (matching Android GroupMessageUploadService MultipartBody.Builder)
        EnclosureAF.upload(
            multipartFormData: { form in
                let multipartFormData = MetaOnlyForm(form: form)
                // Required fields (matching Android GroupMessageUploadService builder.addFormDataPart)
                multipartFormData.append(Data(model.uid.utf8), withName: "uid")
                multipartFormData.append(Data(model.receiverUid.utf8), withName: "group_id") // group_id instead of friend_id
                multipartFormData.append(Data(), withName: "message")   // E2E: text and shared contacts go only sealed through the inbox
                multipartFormData.append(Data((model.userName ?? "").utf8), withName: "user_name")
                multipartFormData.append(Data("1".utf8), withName: "notification")
                multipartFormData.append(Data(model.dataType.utf8), withName: "dataType")
                multipartFormData.append(Data(model.id.utf8), withName: "model_id")
                multipartFormData.append(Data(model.time.utf8), withName: "sent_time")
                multipartFormData.append(Data((model.fileExtension ?? "").utf8), withName: "extension")
                multipartFormData.append(Data(), withName: "name")
                multipartFormData.append(Data(), withName: "phone")
                multipartFormData.append(Data((model.micPhoto ?? "").utf8), withName: "micPhoto")
                multipartFormData.append(Data((model.miceTiming ?? "").utf8), withName: "miceTiming")
                multipartFormData.append(Data((model.createdBy ?? "").utf8), withName: "created_by") // created_by for groups
                multipartFormData.append(Data((model.caption ?? "").utf8), withName: "caption")
                multipartFormData.append(Data((model.selectionCount ?? "1").utf8), withName: "selection_count")
                multipartFormData.append(Data(userFTokenKey.utf8), withName: "fTokenKey")
                
                // Handle upload_docs (matching Android GroupMessageUploadService logic)
                if model.dataType == Constant.Text || model.dataType == Constant.contact {
                    multipartFormData.append(Data("".utf8), withName: "upload_docs")
                } else if !model.document.isEmpty {
                    // File exists in Firebase Storage, send the URL
                    print("📤 File exists, sending Firebase URL for upload_docs: \(MediaCrypto.stripKey(model.document))")
                    multipartFormData.append(Data(model.document.utf8), withName: "upload_docs")
                } else if let filePath = filePath, !filePath.isEmpty, !selectionBunchPreUploaded {
                    // File does not exist, upload the local file
                    let fileURL = URL(fileURLWithPath: filePath)
                    if FileManager.default.fileExists(atPath: filePath) {
                        let fileSize = (try? FileManager.default.attributesOfItem(atPath: filePath)[.size] as? Int64) ?? 0
                        if fileSize <= 200 * 1024 * 1024 { // 200MB limit
                            // Get mime type inline (avoiding closure capture issue)
                            let fileExtension = (filePath as NSString).pathExtension.lowercased()
                            let mimeType: String?
                            switch fileExtension {
                            case "jpg", "jpeg":
                                mimeType = "image/jpeg"
                            case "png":
                                mimeType = "image/png"
                            case "mp4":
                                mimeType = "video/mp4"
                            case "pdf":
                                mimeType = "application/pdf"
                            case "mp3":
                                mimeType = "audio/mpeg"
                            default:
                                mimeType = nil
                            }
                            
                            multipartFormData.append(
                                fileURL,
                                withName: "upload_docs",
                                fileName: fileURL.lastPathComponent,
                                mimeType: mimeType ?? "application/octet-stream"
                            )
                            print("📤 Uploading local file for upload_docs: \(filePath)")
                        } else {
                            print("🚫 File exceeds 200MB: \(filePath)")
                            multipartFormData.append(Data("".utf8), withName: "upload_docs")
                        }
                    } else {
                        print("🚫 File does not exist: \(filePath)")
                        multipartFormData.append(Data("".utf8), withName: "upload_docs")
                    }
                } else {
                    print("⚠️ No file to upload and no Firebase URL available")
                    multipartFormData.append(Data("".utf8), withName: "upload_docs")
                }
                
                // Add thumbnail if available (matching Android)
                if let thumbnail = model.thumbnail, !thumbnail.isEmpty {
                    multipartFormData.append(Data(thumbnail.utf8), withName: "thumbnail")
                } else {
                    multipartFormData.append(Data("".utf8), withName: "thumbnail")
                }
                
                // Add fileNameThumbnail if available (matching Android)
                if let fileNameThumbnail = model.fileNameThumbnail, !fileNameThumbnail.isEmpty {
                    multipartFormData.append(Data(fileNameThumbnail.utf8), withName: "fileNameThumbnail")
                } else {
                    multipartFormData.append(Data("".utf8), withName: "fileNameThumbnail")
                }
            },
            to: CREATE_GROUP_CHATTING,
            method: .post
        ).responseJSON { response in
            switch response.result {
            case .success(let value):
                print("📩 Server response: \(value)")
                
                guard let json = value as? [String: Any] else {
                    print("🚫 Invalid JSON response")
                    completion(false, "Invalid response format")
                    return
                }
                
                // Handle error_code as either Int or String (matching Android)
                let errorCode: Int
                if let errorCodeInt = json["error_code"] as? Int {
                    errorCode = errorCodeInt
                } else if let errorCodeString = json["error_code"] as? String,
                          let errorCodeInt = Int(errorCodeString) {
                    errorCode = errorCodeInt
                } else {
                    print("🚫 Invalid error_code in response")
                    completion(false, "Invalid response format")
                    return
                }
                
                if errorCode == 200 {
                    // Success - update Firebase Realtime Database
                    if let data = json["data"] as? [String: Any] {
                        // Extract group_members from response (matching Android)
                        let groupMembers = data["group_members"] as? [[String: Any]] ?? []
                        
                        print("✅ [GROUP_UPLOAD] API success for modelId=\(model.id)")
                        print("✅ [GROUP_UPLOAD] Extracted group_members count: \(groupMembers.count)")
                        
                        self.updateGroupFirebaseDatabase(model: model) { success in
                            if success {
                                print("✅ [GROUP_UPLOAD] Firebase update successful for modelId=\(model.id)")
                                
                                // Call notification API after successful upload (matching Android end_notification_api_group)
                                if !groupMembers.isEmpty {
                                    print("📲 [GROUP_NOTIFICATION] Calling end_notification_api_group for modelId=\(model.id) with \(groupMembers.count) members")
                                    self.sendGroupNotificationAPI(
                                        model: model,
                                        userFTokenKey: userFTokenKey,
                                        deviceType: senderDeviceType,
                                        groupMembers: groupMembers
                                    )
                                } else {
                                    print("⚠️ [GROUP_NOTIFICATION] Skipping notification API - group_members is empty for modelId=\(model.id)")
                                }
                                completion(true, nil)
                            } else {
                                print("🚫 [GROUP_UPLOAD] Firebase update failed for modelId=\(model.id)")
                                completion(false, "Firebase update failed")
                            }
                        }
                    } else {
                        print("⚠️ [GROUP_UPLOAD] API success but no data field in response for modelId=\(model.id)")
                        completion(true, nil) // API success but no data
                    }
                } else if errorCode == 205 {
                    let errorMessage = json["message"] as? String ?? "Unknown error"
                    print("🚫 Server error 205: \(errorMessage)")
                    completion(false, errorMessage)
                } else {
                    let errorMessage = json["message"] as? String ?? "Unknown error"
                    print("🚫 Server error: \(errorMessage)")
                    Constant.showToast(message: errorMessage)
                    completion(false, errorMessage)
                }
                
            case .failure(let error):
                print("🚫 Network error: \(error.localizedDescription)")
                completion(false, error.localizedDescription)
            }
        }
    }
    
    // MARK: - Update Firebase Realtime Database for Groups (matching Android GroupMessageUploadService.writeToRealtimeDatabase)
    private func updateGroupFirebaseDatabase(model: GroupChatMessage, completion: @escaping (Bool) -> Void) {
        
        // Create chatKey (matching Android: senderId + groupId)
        let chatKey = (model.uid + model.receiverUid).replacingOccurrences(of: ".", with: "_")
            .replacingOccurrences(of: "#", with: "_")
            .replacingOccurrences(of: "$", with: "_")
            .replacingOccurrences(of: "[", with: "_")
            .replacingOccurrences(of: "]", with: "_")
        
        print("🔥 FirebaseStructure: ChatKey=\(chatKey), ModelID=\(model.id), UID=\(model.uid), GroupID=\(model.receiverUid)")
        
        // Convert model to dictionary (matching Android group_messageModel.toMap())
        var messageMap = model.toDictionary()
        messageMap["timestamp"] = Int64(Date().timeIntervalSince1970 * 1000)
        
        // #16g-3: the group history lives on the phone (no Firebase copy any more);
        // members get the message through the inbox (sendGroupToMembersThroughInbox).
        _ = chatKey
        // Kept at the time it was written (ids made on the phone carry it), so a message sent
        // again later stays under its own date (Android same).
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        ChatSync.groupMessageSaved(groupId: model.receiverUid, modelId: model.id, body: messageMap,
                                   ts: min(ChatSync.pushKeyTime(model.id) ?? now, now))
        completion(true)
    }
    
    // MARK: - Update Firebase Realtime Database (matching Android database.updateChildren)
    private func updateFirebaseDatabase(model: ChatMessage, completion: @escaping (Bool) -> Void) {
        
        // Create senderRoom and receiverRoom (matching Android)
        let senderRoom = model.uid + model.receiverId
        let receiverRoom = model.receiverId + model.uid
        
        print("🔥 FirebaseStructure: SenderRoom=\(senderRoom), ReceiverRoom=\(receiverRoom)")
        print("🔥 FirebaseStructure: ModelID=\(model.id), UID=\(model.uid), ReceiverUID=\(model.receiverId)")
        
        // Convert model to dictionary (matching Android model.toMap())
        var senderMap = modelToDictionary(model: model)
        senderMap["timestamp"] = Int64(Date().timeIntervalSince1970 * 1000)
        
        // Update selectionBunch if available
        if let selectionBunch = model.selectionBunch, !selectionBunch.isEmpty {
            var selectionBunchArray: [[String: Any]] = []
            for bunch in selectionBunch {
                selectionBunchArray.append([
                    "imgUrl": bunch.imgUrl,
                    "fileName": bunch.fileName
                ])
            }
            senderMap["selectionBunch"] = selectionBunchArray
            print("🔥 Updated senderMap with selectionBunch: \(selectionBunchArray.count) items")
        }
        
        var receiverMap = modelToDictionary(model: model)
        receiverMap["timestamp"] = Int64(Date().timeIntervalSince1970 * 1000)
        
        // Update selectionBunch for receiver
        if let selectionBunch = model.selectionBunch, !selectionBunch.isEmpty {
            var selectionBunchArray: [[String: Any]] = []
            for bunch in selectionBunch {
                selectionBunchArray.append([
                    "imgUrl": bunch.imgUrl,
                    "fileName": bunch.fileName
                ])
            }
            receiverMap["selectionBunch"] = selectionBunchArray
            print("🔥 Updated receiverMap with selectionBunch: \(selectionBunchArray.count) items")
        }
        
        // #16g-2: no Firebase "chats" copy any more; the message goes through the inbox
        // (store-and-forward, same as Android) and lives in each phone's history.
        var inboxBody = senderMap   // includes selectionBunch (multi-image messages)
        // Written time (from the message id), not the send time: a message queued while offline
        // and sent again later keeps its place in the chat on both phones.
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        inboxBody["timestamp"] = min(ChatSync.pushKeyTime(model.id) ?? nowMs, nowMs)
        InboxClient.shared.sendMessage(inboxBody)
        _ = receiverMap

        // #16h-1: no Firebase chattingSocket signal; the receiver's list refreshes from the inbox
        completion(true)
    }
    
    // MARK: - Convert ChatMessage to Dictionary (matching Android model.toMap())
    private func modelToDictionary(model: ChatMessage) -> [String: Any] {
        var map: [String: Any] = [:]
        
        map["uid"] = model.uid
        map["message"] = model.message
        map["time"] = model.time
        map["document"] = model.document
        map["dataType"] = model.dataType
        map["extension"] = model.fileExtension ?? ""
        map["name"] = model.name ?? ""
        map["phone"] = model.phone ?? ""
        map["micPhoto"] = model.micPhoto ?? ""
        map["miceTiming"] = model.miceTiming ?? ""
        map["userName"] = model.userName ?? ""
        map["replytextData"] = model.replytextData ?? ""
        map["replyKey"] = model.replyKey ?? ""
        map["replyType"] = model.replyType ?? ""
        map["replyOldData"] = model.replyOldData ?? ""
        map["replyCrtPostion"] = model.replyCrtPostion ?? ""
        map["modelId"] = model.id
        map["receiverUid"] = model.receiverId
        map["forwaredKey"] = model.forwaredKey ?? ""
        map["groupName"] = model.groupName ?? ""
        map["docSize"] = model.docSize ?? ""
        map["fileName"] = model.fileName ?? ""
        map["thumbnail"] = model.thumbnail ?? ""
        map["fileNameThumbnail"] = model.fileNameThumbnail ?? ""
        map["caption"] = model.caption ?? ""
        map["notification"] = model.notification
        map["currentDate"] = model.currentDate ?? ""
        map["emojiCount"] = model.emojiCount ?? ""
        map["imageWidth"] = model.imageWidth ?? ""
        map["imageHeight"] = model.imageHeight ?? ""
        map["aspectRatio"] = model.aspectRatio ?? ""
        map["selectionCount"] = model.selectionCount ?? ""
        map["receiverLoader"] = model.receiverLoader
        
        // Convert emojiModel array
        if let emojiModels = model.emojiModel {
            var emojiArray: [[String: String]] = []
            for emoji in emojiModels {
                emojiArray.append([
                    "name": emoji.name,
                    "emoji": emoji.emoji
                ])
            }
            map["emojiModel"] = emojiArray
        }
        
        // Convert selectionBunch array
        if let selectionBunch = model.selectionBunch {
            var selectionBunchArray: [[String: String]] = []
            for bunch in selectionBunch {
                selectionBunchArray.append([
                    "imgUrl": bunch.imgUrl,
                    "fileName": bunch.fileName
                ])
            }
            map["selectionBunch"] = selectionBunchArray
        }
        
        return map
    }
    
    /// Normalizes device_type for send_notification_api: backend expects "1" (Android) or "2" (iOS). If API returned a UUID (e.g. get_profile), send "2" for iOS app so backend adds FCM notification block.
    private func normalizedSenderDeviceTypeForNotification(_ deviceType: String) -> String {
        if deviceType == "1" || deviceType == "2" { return deviceType }
        // UUID or other value from get_profile -> backend expects "2" for iOS
        return "2"
    }
    
    // MARK: - Send Push Notification (matching Android sendPushNotification)
    private func sendPushNotificationIfNeeded(
        model: ChatMessage,
        userFTokenKey: String,
        deviceType: String,
        receiverDeviceType: String? = nil
    ) {
        let uid = UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? ""
        
        // Validate FCM token before sending notification
        let isValidFCMToken = !userFTokenKey.isEmpty && 
                               userFTokenKey != "apns_missing" && 
                               !userFTokenKey.lowercased().contains("missing")
        
        // #20: the server finds the receiver's token by uid, so a missing token is fine.
        if !isValidFCMToken && model.receiverId.isEmpty {
            print("⚠️ [SEND_NOTIFICATION_API] Skipping notification - invalid FCM token: '\(userFTokenKey)'")
            print("⚠️ [SEND_NOTIFICATION_API] Receiver (uid: \(model.receiverId)) has not registered a valid FCM token")
            return
        }
        
        // Only send if receiver is not the current user
        if model.receiverId != uid {
            let messageBody: String
            switch model.dataType {
            case Constant.Text:
                messageBody = model.message
            case Constant.img:
                messageBody = "You have a new Image"
            case Constant.contact:
                messageBody = "You have a new Contact"
            case Constant.voiceAudio:
                messageBody = "You have a new Audio"
            case Constant.video:
                messageBody = "You have a new Video"
            default:
                messageBody = "You have a new File"
            }
            
            // Get sender info
            let senderId = Constant.SenderIdMy
            let userName = UserDefaults.standard.string(forKey: Constant.full_name) ?? ""
            let profile = UserDefaults.standard.string(forKey: Constant.profilePic) ?? ""
            let myFcmToken = UserDefaults.standard.string(forKey: Constant.FCM_TOKEN) ?? ""
            
            sendNotificationAPI(
                userFTokenKey: userFTokenKey,
                userName: model.userName ?? "",
                message: messageBody,
                senderId: senderId,
                userName1: userName,
                profile: profile,
                sentTime: model.time,
                deviceType: deviceType,
                receiverDeviceType: receiverDeviceType,
                model: model,
                myFcmToken: myFcmToken
            )
        }
    }
    
    // MARK: - Send Notification API (matching Android end_notification_api)
    private func sendNotificationAPI(
        userFTokenKey: String,
        userName: String,
        message: String,
        senderId: String,
        userName1: String,
        profile: String,
        sentTime: String,
        deviceType: String,
        receiverDeviceType: String? = nil,
        model: ChatMessage,
        myFcmToken: String
    ) {
        // Truncate message to 100 words (matching Android truncateToWords)
        let truncatedMessage = truncateToWords(message, maxWords: 100)
        
        print("📲 [SEND_NOTIFICATION_API] Preparing notification for modelId: \(model.id), uid: \(model.uid), receiverUid: \(model.receiverId)")
        print("📲 [SEND_NOTIFICATION_API] Device token (userFTokenKey): \(userFTokenKey.isEmpty ? "EMPTY" : "\(userFTokenKey.prefix(50))...")")
        print("📲 [SEND_NOTIFICATION_API] My FCM token: \(myFcmToken.isEmpty ? "EMPTY" : "\(myFcmToken.prefix(50))...")")
        
        // Get access token (matching Android Accesstoken.getAccessToke())
        // For now, we'll get it from a helper - you may need to implement GoogleCredentials in iOS
        getAccessToken { [weak self] accessToken in
            guard let self = self else { return }
            
            // ✅ FIX: Only proceed when we have a real OAuth2 access token.
            // NEVER use the FCM registration token as an OAuth2 bearer — FCM rejects it with
            // UNAUTHENTICATED, which silently kills iOS → iOS chat notifications.
            guard let token = accessToken, !token.isEmpty else {
                print("🚫 [SEND_NOTIFICATION_API] OAuth2 access token unavailable for modelId: \(model.id) — skipping notification")
                print("🚫 [SEND_NOTIFICATION_API] Ensure generateAccessTokenLocally() can sign the JWT (PKCS#1 extraction must succeed)")
                return
            }
            let finalAccessToken = token
            print("✅ [SEND_NOTIFICATION_API] Using OAuth2 access token for modelId: \(model.id)")
            print("🔑 [SEND_NOTIFICATION_API] Token length: \(token.count) chars, prefix: \(token.prefix(20))...")
            print("🔑 [SEND_NOTIFICATION_API] Valid Google OAuth2 format: \(token.hasPrefix("ya29."))")
            
            // Build JSON request (matching backend PHP send_notification_api parameters)
            var requestJson: [String: Any] = [:]
            
            // Validate FCM token before sending
            if (userFTokenKey.isEmpty || userFTokenKey == "apns_missing" || userFTokenKey.lowercased().contains("missing"))
                && model.receiverId.isEmpty {   // #20: by uid otherwise
                print("🚫 [SEND_NOTIFICATION_API] Invalid FCM token detected: '\(userFTokenKey)' - skipping notification")
                print("🚫 [SEND_NOTIFICATION_API] Receiver (uid: \(model.receiverId)) needs to register a valid FCM token")
                return
            }
            
            // Required fields
            requestJson["deviceToken"] = self.safeString(userFTokenKey)
            requestJson["accessToken"] = self.safeString(finalAccessToken)
            
            // Notification fields
            requestJson["title"] = self.safeString(userName)
            requestJson["body"] = self.safeString(truncatedMessage)
            requestJson["receiverKey"] = self.safeString(senderId)
            requestJson["user_name"] = self.safeString(userName1)
            requestJson["photo"] = self.safeString(profile)
            requestJson["currentDateTimeString"] = self.safeString(sentTime)
            // device_type / deviceType = selected user's original device_type from get_user_active_chat_list (e.g. Priti "1", Ram "CED8A147-..."). Pass as-is.
            let targetDeviceType: String
            if let rdt = receiverDeviceType, !rdt.isEmpty {
                targetDeviceType = rdt
                print("[NOTIF_RECEIVER_DEVICE] receiver_uid=\(model.receiverId) device_type=\(rdt)")
            } else {
                targetDeviceType = normalizedSenderDeviceTypeForNotification(deviceType)
                print("[NOTIF_RECEIVER_DEVICE] receiver_uid=\(model.receiverId) device_type=\(targetDeviceType) (fallback: not in cache)")
            }
            requestJson["deviceType"] = self.safeString(targetDeviceType)
            requestJson["device_type"] = self.safeString(targetDeviceType)
            if let rdt = receiverDeviceType, !rdt.isEmpty {
                requestJson["receiverDeviceType"] = self.safeString(rdt)
                requestJson["receiver_device_type"] = self.safeString(rdt)
            }
            if !deviceType.isEmpty {
                let normalizedSender = normalizedSenderDeviceTypeForNotification(deviceType)
                requestJson["sender_device_type"] = self.safeString(normalizedSender)
                requestJson["senderDeviceType"] = self.safeString(normalizedSender)
            }
            requestJson["click_action"] = "OPEN_ACTIVITY_1"
            requestJson["icon"] = "notification_icon"
            requestJson["selectionCount"] = self.safeString(model.selectionCount ?? "1")
            
            // Message fields (matching backend PHP parameters)
            requestJson["uid"] = self.safeString(model.uid)
            requestJson["message"] = self.safeString(truncatedMessage)
            requestJson["time"] = self.safeString(sentTime)
            requestJson["document"] = self.safeString(model.document)
            requestJson["dataType"] = self.safeString(model.dataType)
            requestJson["extension"] = self.safeString(model.fileExtension ?? "")
            requestJson["name"] = self.safeString(model.name ?? "")
            requestJson["phone"] = self.safeString(model.phone ?? "")
            requestJson["miceTiming"] = self.safeString(model.miceTiming ?? "")
            requestJson["micPhoto"] = self.safeString(model.micPhoto ?? "")
            requestJson["userName"] = self.safeString(userName)
            requestJson["replytextData"] = self.safeString(model.replytextData ?? "")
            requestJson["replyKey"] = self.safeString(model.replyKey ?? "")
            requestJson["replyType"] = self.safeString(model.replyType ?? "")
            requestJson["replyOldData"] = self.safeString(model.replyOldData ?? "")
            requestJson["replyCrtPostion"] = self.safeString(model.replyCrtPostion ?? "")
            requestJson["modelId"] = self.safeString(model.id)
            requestJson["receiverUid"] = self.safeString(model.receiverId)
            requestJson["forwaredKey"] = self.safeString(model.forwaredKey ?? "")
            requestJson["groupName"] = self.safeString(model.groupName ?? "")
            requestJson["docSize"] = self.safeString(model.docSize ?? "")
            requestJson["fileName"] = self.safeString(model.fileName ?? "")
            requestJson["thumbnail"] = self.safeString(model.thumbnail ?? "")
            requestJson["fileNameThumbnail"] = self.safeString(model.fileNameThumbnail ?? "")
            requestJson["caption"] = self.safeString(model.caption ?? "")
            requestJson["notification"] = String(model.notification) // Firebase FCM requires strings, not integers
            requestJson["currentDate"] = self.safeString(model.currentDate ?? "")
            requestJson["senderTokenReply"] = self.safeString(myFcmToken)
            requestJson["userFcmToken"] = self.safeString(userFTokenKey) // Backend uses deviceToken for userFcmTokenPower
            
            E2EPush.seal(&requestJson)   // #18c: content only end-to-end encrypted
            print("📲 [SEND_NOTIFICATION_API] Notification request JSON for modelId: \(model.id): \(requestJson)")
            
            // Send POST request (matching Android OkHttp POST)
            let endpoint = Constant.baseURL + "EmojiController/send_notification_api"
            
            guard let url = URL(string: endpoint) else {
                print("🚫 [SEND_NOTIFICATION_API] Invalid notification URL: \(endpoint)")
                return
            }
            
            var request = URLRequest(url: url)
            request.addEnclosureSession()
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            
            do {
                request.httpBody = try JSONSerialization.data(withJSONObject: requestJson)
            } catch {
                print("🚫 [SEND_NOTIFICATION_API] Failed to serialize notification JSON: \(error.localizedDescription)")
                return
            }
            
            print("📲 [SEND_NOTIFICATION_API] Sending notification to URL: \(endpoint) for modelId: \(model.id)")
            
            URLSession.shared.dataTask(with: request) { data, response, error in
                if let error = error {
                    print("🚫 [SEND_NOTIFICATION_API] Notification failed for modelId: \(model.id): \(error.localizedDescription)")
                    return
                }
                
                if let httpResponse = response as? HTTPURLResponse {
                    let statusCode = httpResponse.statusCode
                    let responseBody = data != nil ? String(data: data!, encoding: .utf8) ?? "" : ""
                    print("📲 [SEND_NOTIFICATION_API] Notification response for modelId: \(model.id), Status: \(statusCode), Body: \(responseBody)")
                    
                    if (200...299).contains(statusCode) {
                        // Check if FCM returned an error in the response body
                        if responseBody.contains("THIRD_PARTY_AUTH_ERROR") || responseBody.contains("UNAUTHENTICATED") {
                            print("⚠️ [SEND_NOTIFICATION_API] Backend API succeeded (200) but FCM rejected the access token")
                            print("⚠️ [SEND_NOTIFICATION_API] This may indicate a backend issue - backend should use token as 'Bearer <token>' in Authorization header")
                            print("⚠️ [SEND_NOTIFICATION_API] Token format is correct (ya29.c...), matching Android implementation")
                        } else {
                            print("✅ [SEND_NOTIFICATION_API] Notification sent successfully")
                        }
                    } else {
                        print("🚫 [SEND_NOTIFICATION_API] Notification HTTP error \(statusCode): \(responseBody)")
                    }
                }
            }.resume()
        }
    }
    
    // MARK: - Send Voice Call Notification via Backend API (supports Android & iOS)
    func sendVoiceCallNotification(
        receiverToken: String,
        receiverDeviceType: String,
        receiverId: String,
        receiverPhone: String,
        roomId: String,
        voipToken: String? = nil  // 🆕 VoIP token for iOS CallKit
    ) {
        let trimmedToken = receiverToken.trimmingCharacters(in: .whitespacesAndNewlines)
        // #20: with the receiver's uid the server finds their tokens itself.
        guard (!trimmedToken.isEmpty && trimmedToken != "apns_missing") || !receiverId.isEmpty else {
            print("⚠️ [VOICE_CALL_NOTIFICATION] Skipping - invalid receiver token")
            return
        }
        
        let myUid = UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? ""
        let myName = UserDefaults.standard.string(forKey: Constant.full_name) ?? ""
        let myPhoto = UserDefaults.standard.string(forKey: Constant.profilePic) ?? ""
        let myPhone = UserDefaults.standard.string(forKey: Constant.PHONE_NUMBERKEY) ?? ""
        
        // Get VoIP token for iOS devices
        let trimmedVoipToken = voipToken?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        
        print("📞 [VOICE_CALL_NOTIFICATION] Preparing notification:")
        print("   - Receiver Token: \(trimmedToken)")
        print("   - Device Type: \(receiverDeviceType)")
        print("   - Receiver ID: \(receiverId)")
        if receiverDeviceType != "1" && !trimmedVoipToken.isEmpty {
            print("   - VoIP Token: \(trimmedVoipToken.prefix(20))... ✅")
        }
        
        getAccessToken { [weak self] accessToken in
            guard let self = self else { return }
            guard let token = accessToken, !token.isEmpty else {
                print("⚠️ [VOICE_CALL_NOTIFICATION] Failed to get access token")
                return
            }
            
            // Call backend API which handles device_type routing
            self.sendVoiceCallNotificationToBackend(
                deviceToken: trimmedToken,
                accessToken: token,
                deviceType: receiverDeviceType,
                receiverId: receiverId,
                receiverPhone: receiverPhone,
                roomId: roomId,
                senderUid: myUid,
                senderName: myName,
                senderPhoto: myPhoto,
                senderPhone: myPhone,
                voipToken: trimmedVoipToken  // 🆕 Pass VoIP token
            )
        }
    }
    
    // MARK: - Send Voice Call Notification Directly to FCM (matching Android FcmNotificationsSender)
    private func sendVoiceCallNotificationToBackend(
        deviceToken: String,
        accessToken: String,
        deviceType: String,
        receiverId: String,
        receiverPhone: String,
        roomId: String,
        senderUid: String,
        senderName: String,
        senderPhoto: String,
        senderPhone: String = "",
        voipToken: String? = nil  // 🆕 VoIP token for iOS CallKit
    ) {
        // Sent through PushRelay (our server adds the FCM key).
        let fcmUrl = "https://turn.enclosuremessenger.com/api/push/fcm"
        
        guard URL(string: fcmUrl) != nil else {
            print("⚠️ [VOICE_CALL_NOTIFICATION] Invalid FCM URL")
            return
        }
        
        // Create data payload matching Android FcmNotificationsSender.createExtraData()
        let extraData: [String: Any] = [
            "name": senderName,
            "title": "Enclosure",
            "body": Constant.incomingVoiceCall,
            "icon": "notification_icon",
            "click_action": "OPEN_VOICE_CALL",
            "meetingId": "meetingId",
            "phone": receiverPhone,
            "photo": senderPhoto,
            "token": "",
            "uid": senderUid,
            "receiverId": receiverId,
            "device_type": deviceType,
            "userFcmToken": deviceToken,
            "username": senderUid,
            "createdBy": senderUid,
            "incoming": senderUid,
            "bodyKey": Constant.incomingVoiceCall,
            "roomId": roomId
        ]
        
        // Build message payload based on device type
        var messagePayload: [String: Any]
        
        if deviceType.trimmingCharacters(in: .whitespacesAndNewlines) == "1" {
            // Android device (device_type == "1") - Data-only payload
            messagePayload = [
                "token": deviceToken,
                "data": extraData
            ]
        } else {
            // iOS device (device_type != "1") - SEND VOIP PUSH FOR INSTANT CALLKIT!
            // ⚠️ IMPORTANT: For iOS call notifications, we send VoIP Push to APNs (NOT FCM)
            // This triggers instant CallKit in background/lock screen/terminated states
            
            // 🆕 Use actual VoIP token if available, otherwise fall back to FCM token
            let actualVoipToken = (voipToken != nil && !voipToken!.isEmpty) ? voipToken! : deviceToken
            
            print("📞📞📞 [VOIP] ========================================")
            print("📞 [VOIP] Detected iOS CALL notification!")
            print("📞 [VOIP] Switching to VoIP Push for instant CallKit!")
            if voipToken != nil && !voipToken!.isEmpty {
                print("📞 [VOIP] Using provided VoIP token: \(actualVoipToken.prefix(20))... ✅")
            } else {
                print("⚠️ [VOIP] No VoIP token provided, using FCM token as fallback")
            }
            print("📞 [VOIP] ========================================")
            
            // Send VoIP Push directly to APNs
            sendVoIPPushToAPNs(
                voipToken: actualVoipToken,  // ✅ Use actual VoIP token from contact/call log
                senderUid: senderUid,
                senderName: senderName,
                senderPhoto: senderPhoto,
                senderPhone: senderPhone,
                roomId: roomId,
                receiverId: receiverId,
                receiverPhone: receiverPhone,
                bodyKey: Constant.incomingVoiceCall,
                accessToken: accessToken
            )
            
            print("✅ [VOIP] VoIP Push sent - iOS will show instant CallKit!")
            print("✅ [VOIP] Skipping FCM notification for voice call")
            return  // IMPORTANT: Don't send FCM for voice calls!
        }
        
        let fcmPayload: [String: Any] = [
            "message": messagePayload
        ]
        
        print("📞 [VOICE_CALL_NOTIFICATION] Sending directly to FCM")
        print("📞 [VOICE_CALL_NOTIFICATION] Device Type: \(deviceType) (1=Android, other=iOS)")
        if deviceType.trimmingCharacters(in: .whitespacesAndNewlines) == "1" {
            print("📞 [VOICE_CALL_NOTIFICATION] Using Android payload (data-only)")
        } else {
            print("📞 [VOICE_CALL_NOTIFICATION] Using iOS CallKit payload (USER-VISIBLE notification)")
            print("📞 [VOICE_CALL_NOTIFICATION] Changed from silent push to user-visible (fixes SwiftUI scene issue)")
            print("📞 [VOICE_CALL_NOTIFICATION] NotificationDelegate will intercept and trigger CallKit")
        }
        
        // Log the complete payload being sent
        print("📤 [VOICE_CALL_NOTIFICATION] ========== SENDING PAYLOAD ==========")
        if let jsonData = try? JSONSerialization.data(withJSONObject: fcmPayload, options: .prettyPrinted),
           let jsonString = String(data: jsonData, encoding: .utf8) {
            print("📤 [VOICE_CALL_NOTIFICATION] FCM Payload:\n\(jsonString)")
        } else {
            print("📤 [VOICE_CALL_NOTIFICATION] Payload: \(fcmPayload)")
        }
        print("📤 [VOICE_CALL_NOTIFICATION] ========================================")
        
        // Sent through our server, which holds the FCM key (PushRelay).
        // #19c: the caller and the call room id travel end-to-end encrypted.
        DispatchQueue.global(qos: .userInitiated).async {
            var sealed = fcmPayload
            guard E2EPush.sealCallFcm(&sealed, to: receiverId) else { return }
            sealed["to_uid"] = receiverId   // #20: the server puts in the receiver's token
            PushRelay.sendFcm(sealed) { status, body in
                print(status == 200 ? "✅ [VOICE_CALL_NOTIFICATION] Call notification sent" : "❌ [VOICE_CALL_NOTIFICATION] Relay \(status): \(body)")
            }
        }
    }
    
    // MARK: - Send VoIP Push to APNs for Instant CallKit
    private func sendVoIPPushToAPNs(
        voipToken: String,
        senderUid: String = "",
        senderName: String,
        senderPhoto: String,
        senderPhone: String = "",
        roomId: String,
        receiverId: String,
        receiverPhone: String,
        bodyKey: String,
        accessToken: String
    ) {
        print("📞 [VOIP] Starting VoIP Push to APNs")
        print("📞 [VOIP] VoIP Token: \(voipToken.prefix(20))...")
        
        // TODO: Get actual VoIP token from database
        // For now, assuming deviceToken might be VoIP token
        // In production: ChatCacheManager.shared.getVoIPToken(for: receiverId) { voipToken in ... }
        
        // Create VoIP push payload.
        // VoIP pushes MUST include aps with content-available=1.
        let voipPayload: [String: Any] = [
            "aps": ["content-available": 1],
            "name": senderName,
            "photo": senderPhoto,
            "roomId": roomId,
            "receiverId": receiverId,
            "phone": receiverPhone,
            "bodyKey": bodyKey,
            "user_nameKey": senderName,
            "uid": senderUid,
            "incoming": senderUid,
            "senderPhone": senderPhone
        ]
        
        // Our server holds the APNs key and tries production, then sandbox.
        // #19c: the caller and the call room id travel end-to-end encrypted.
        DispatchQueue.global(qos: .userInitiated).async {
            var sealed = voipPayload
            guard E2EPush.sealCall(&sealed, to: receiverId) else { return }
            PushRelay.sendVoip(token: voipToken, payload: sealed, toUid: receiverId) { status, body in
                print(status == 200 ? "✅ [VOIP] VoIP push sent via relay" : "❌ [VOIP] Relay \(status): \(body)")
            }
        }
    }

    // MARK: - Send Video Call Notification via Backend API (supports Android & iOS)
    func sendVideoCallNotification(
        receiverToken: String,
        receiverDeviceType: String,
        receiverId: String,
        receiverPhone: String,
        roomId: String,
        voipToken: String? = nil  // 🆕 VoIP token for iOS CallKit
    ) {
        let trimmedToken = receiverToken.trimmingCharacters(in: .whitespacesAndNewlines)
        // #20: with the receiver's uid the server finds their tokens itself.
        guard (!trimmedToken.isEmpty && trimmedToken != "apns_missing") || !receiverId.isEmpty else {
            print("⚠️ [VIDEO_CALL_NOTIFICATION] Skipping - invalid receiver token")
            return
        }
        
        let myUid = UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? ""
        let myName = UserDefaults.standard.string(forKey: Constant.full_name) ?? ""
        let myPhoto = UserDefaults.standard.string(forKey: Constant.profilePic) ?? ""
        let myPhone = UserDefaults.standard.string(forKey: Constant.PHONE_NUMBERKEY) ?? ""
        
        // Get VoIP token for iOS devices
        let trimmedVoipToken = voipToken?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        
        print("📹 [VIDEO_CALL_NOTIFICATION] Preparing notification:")
        print("   - Receiver Token: \(trimmedToken)")
        print("   - Device Type: \(receiverDeviceType)")
        print("   - Receiver ID: \(receiverId)")
        if receiverDeviceType != "1" && !trimmedVoipToken.isEmpty {
            print("   - VoIP Token: \(trimmedVoipToken.prefix(20))... ✅")
        }
        
        getAccessToken { [weak self] accessToken in
            guard let self = self else { return }
            guard let token = accessToken, !token.isEmpty else {
                print("⚠️ [VIDEO_CALL_NOTIFICATION] Failed to get access token")
                return
            }
            
            // Call backend API which handles device_type routing
            self.sendVideoCallNotificationToBackend(
                deviceToken: trimmedToken,
                accessToken: token,
                deviceType: receiverDeviceType,
                receiverId: receiverId,
                receiverPhone: receiverPhone,
                roomId: roomId,
                senderUid: myUid,
                senderName: myName,
                senderPhoto: myPhoto,
                senderPhone: myPhone,
                voipToken: trimmedVoipToken  // 🆕 Pass VoIP token
            )
        }
    }
    
    // MARK: - Send Video Call Notification Directly to FCM (matching Android FcmNotificationsSender)
    private func sendVideoCallNotificationToBackend(
        deviceToken: String,
        accessToken: String,
        deviceType: String,
        receiverId: String,
        receiverPhone: String,
        roomId: String,
        senderUid: String,
        senderName: String,
        senderPhoto: String,
        senderPhone: String = "",
        voipToken: String? = nil  // 🆕 VoIP token for iOS CallKit
    ) {
        // Sent through PushRelay (our server adds the FCM key).
        let fcmUrl = "https://turn.enclosuremessenger.com/api/push/fcm"
        
        guard URL(string: fcmUrl) != nil else {
            print("⚠️ [VIDEO_CALL_NOTIFICATION] Invalid FCM URL")
            return
        }
        
        // Create data payload matching Android FcmNotificationsSender.createExtraData()
        let extraData: [String: Any] = [
            "name": senderName,
            "title": "Enclosure",
            "body": "Incoming video call",
            "icon": "notification_icon",
            "click_action": "OPEN_VIDEO_CALL",
            "meetingId": "meetingId",
            "phone": receiverPhone,
            "photo": senderPhoto,
            "token": "",
            "uid": senderUid,
            "receiverId": receiverId,
            "device_type": deviceType,
            "userFcmToken": deviceToken,
            "username": senderUid,
            "createdBy": senderUid,
            "incoming": senderUid,
            "bodyKey": "Incoming video call",
            "roomId": roomId
        ]
        
        // Build message payload based on device type
        var messagePayload: [String: Any]
        
        if deviceType.trimmingCharacters(in: .whitespacesAndNewlines) == "1" {
            // Android device (device_type == "1") - Data-only payload
            messagePayload = [
                "token": deviceToken,
                "data": extraData
            ]
        } else {
            // iOS device (device_type != "1") - SEND VOIP PUSH FOR INSTANT CALLKIT!
            // ⚠️ IMPORTANT: For iOS call notifications, we send VoIP Push to APNs (NOT FCM)
            // This triggers instant CallKit in background/lock screen/terminated states
            
            // 🆕 Use actual VoIP token if available, otherwise fall back to FCM token
            let actualVoipToken = (voipToken != nil && !voipToken!.isEmpty) ? voipToken! : deviceToken
            
            print("📹📹📹 [VOIP] ========================================")
            print("📹 [VOIP] Detected iOS VIDEO CALL notification!")
            print("📹 [VOIP] Switching to VoIP Push for instant CallKit!")
            if voipToken != nil && !voipToken!.isEmpty {
                print("📹 [VOIP] Using provided VoIP token: \(actualVoipToken.prefix(20))... ✅")
            } else {
                print("⚠️ [VOIP] No VoIP token provided, using FCM token as fallback")
            }
            print("📹 [VOIP] ========================================")
            
            // Send VoIP Push directly to APNs
            sendVoIPPushToAPNs(
                voipToken: actualVoipToken,  // ✅ Use actual VoIP token from contact/call log
                senderUid: senderUid,
                senderName: senderName,
                senderPhoto: senderPhoto,
                senderPhone: senderPhone,
                roomId: roomId,
                receiverId: receiverId,
                receiverPhone: receiverPhone,
                bodyKey: Constant.incomingVideoCall,
                accessToken: accessToken
            )
            
            print("✅ [VOIP] VoIP Push sent - iOS will show instant CallKit!")
            print("✅ [VOIP] Skipping FCM notification for video call")
            return  // IMPORTANT: Don't send FCM for video calls!
        }
        
        // This code only runs for Android devices now
        let fcmPayload: [String: Any] = [
            "message": messagePayload
        ]
        
        print("📹 [VIDEO_CALL_NOTIFICATION] Sending directly to FCM")
        print("📹 [VIDEO_CALL_NOTIFICATION] Device Type: \(deviceType) (1=Android, other=iOS)")
        if deviceType.trimmingCharacters(in: .whitespacesAndNewlines) == "1" {
            print("📹 [VIDEO_CALL_NOTIFICATION] Using Android payload (data-only)")
        } else {
            print("📹 [VIDEO_CALL_NOTIFICATION] Using iOS CallKit payload (USER-VISIBLE notification)")
            print("📹 [VIDEO_CALL_NOTIFICATION] Changed from silent push to user-visible (fixes SwiftUI scene issue)")
            print("📹 [VIDEO_CALL_NOTIFICATION] NotificationDelegate will intercept and trigger CallKit")
        }
        
        // Log the complete payload being sent
        print("📤 [VIDEO_CALL_NOTIFICATION] ========== SENDING PAYLOAD ==========")
        if let jsonData = try? JSONSerialization.data(withJSONObject: fcmPayload, options: .prettyPrinted),
           let jsonString = String(data: jsonData, encoding: .utf8) {
            print("📤 [VIDEO_CALL_NOTIFICATION] FCM Payload:\n\(jsonString)")
        } else {
            print("📤 [VIDEO_CALL_NOTIFICATION] Payload: \(fcmPayload)")
        }
        print("📤 [VIDEO_CALL_NOTIFICATION] ========================================")
        
        // Sent through our server, which holds the FCM key (PushRelay).
        // #19c: the caller and the call room id travel end-to-end encrypted.
        DispatchQueue.global(qos: .userInitiated).async {
            var sealed = fcmPayload
            guard E2EPush.sealCallFcm(&sealed, to: receiverId) else { return }
            sealed["to_uid"] = receiverId   // #20: the server puts in the receiver's token
            PushRelay.sendFcm(sealed) { status, body in
                print(status == 200 ? "✅ [VIDEO_CALL_NOTIFICATION] Call notification sent" : "❌ [VIDEO_CALL_NOTIFICATION] Relay \(status): \(body)")
            }
        }
    }
    
    // MARK: - Send Group Notification API (matching Android end_notification_api_group)
    /// One inbox message per member, shaped like the backend's 1:1 copy (receiverUid = member).
    private func sendGroupToMembersThroughInbox(model: GroupChatMessage, userName: String, groupMembers: [[String: Any]]) {
        var base: [String: Any] = [
            "uid": model.uid, "message": model.message, "time": model.time, "document": model.document,
            "dataType": model.dataType, "extension": model.fileExtension ?? "", "name": model.name ?? "",
            "phone": model.phone ?? "", "micPhoto": model.micPhoto ?? "", "miceTiming": model.miceTiming ?? "",
            "userName": userName, "replytextData": "", "replyKey": "", "replyType": "", "replyOldData": "",
            "replyCrtPostion": "", "modelId": model.id, "forwaredKey": "", "groupName": "",
            "docSize": model.docSize ?? "", "fileName": model.fileName ?? "", "thumbnail": model.thumbnail ?? "",
            "fileNameThumbnail": model.fileNameThumbnail ?? "", "caption": model.caption ?? "", "notification": 1,
            "currentDate": model.currentDate ?? "", "emojiCount": "", "emojiModel": [["name": "", "emoji": ""]],
            "imageWidth": model.imageWidth ?? "", "imageHeight": model.imageHeight ?? "",
            "aspectRatio": model.aspectRatio ?? "", "selectionCount": model.selectionCount ?? "1",
            "receiverLoader": 0, "timestamp": min(ChatSync.pushKeyTime(model.id) ?? Int64(Date().timeIntervalSince1970 * 1000), Int64(Date().timeIntervalSince1970 * 1000))   // written time: a message sent again keeps its place
        ]
        if let bunch = model.selectionBunch, !bunch.isEmpty {
            base["selectionBunch"] = bunch.map { ["imgUrl": $0.imgUrl, "fileName": $0.fileName] }
        }
        for member in groupMembers {
            let friendId = member["friend_id"].map { "\($0)" } ?? ""
            guard !friendId.isEmpty, friendId != model.uid else { continue }
            var copy = base
            copy["receiverUid"] = friendId
            InboxClient.shared.sendMessage(copy)
        }
    }

    private func sendGroupNotificationAPI(
        model: GroupChatMessage,
        userFTokenKey: String,
        deviceType: String,
        groupMembers: [[String: Any]]
    ) {
        print("📲 [GROUP_NOTIFICATION] ===== START end_notification_api_group =====")
        print("📲 [GROUP_NOTIFICATION] modelId: \(model.id)")
        print("📲 [GROUP_NOTIFICATION] groupId: \(model.receiverUid)")
        print("📲 [GROUP_NOTIFICATION] dataType: \(model.dataType)")
        print("📲 [GROUP_NOTIFICATION] groupMembers count: \(groupMembers.count)")
        
        // Get user info
        let myFcmToken = UserDefaults.standard.string(forKey: Constant.FCM_TOKEN) ?? ""
        let profilePic = UserDefaults.standard.string(forKey: Constant.profilePic) ?? ""
        let userName = model.userName ?? ""
        
        // Determine notification message based on data type (matching Android)
        let notificationMessage: String
        switch model.dataType {
        case Constant.Text:
            notificationMessage = model.message
        case Constant.img:
            notificationMessage = "You have a new Image"
        case Constant.contact:
            notificationMessage = "You have a new Contact"
        case Constant.voiceAudio:
            notificationMessage = "You have a new Audio"
        case Constant.video:
            notificationMessage = "You have a new Video"
        case Constant.doc:
            notificationMessage = "You have a new File"
        default:
            notificationMessage = "You have a new Message"
        }
        
        print("📲 [GROUP_NOTIFICATION] Preparing notification payload for modelId: \(model.id)")
        print("📲 [GROUP_NOTIFICATION] Group ID: \(model.receiverUid), Members: \(groupMembers.count)")
        
        // Note: Android uses FCM token (senderTokenReplyPower) for all access token fields
        // We don't need to retrieve Firebase OAuth access token here
        if myFcmToken.isEmpty {
            print("⚠️ [GROUP_NOTIFICATION] FCM token is empty - notification may fail")
        } else {
            print("✅ [GROUP_NOTIFICATION] Using FCM token for access token fields")
        }
        
        // Truncate message to 100 words (matching Android truncateToWordss)
        let truncatedMessage = self.truncateToWords(notificationMessage, maxWords: 100)
        
        // Build JSON request (matching Android end_notification_api_group parameters)
        // Note: Android uses senderTokenReplyPower (FCM token) for all access token fields
        var requestJson: [String: Any] = [:]
        
        // Access token fields (all set to FCM token, matching Android lines 104-107)
        requestJson["accessToken"] = self.safeString(myFcmToken)
        requestJson["accessTokenKey"] = self.safeString(myFcmToken)
        requestJson["userFcmToken"] = self.safeString(myFcmToken)
        requestJson["senderTokenReply"] = self.safeString(myFcmToken)
        
        // Notification fields (matching Android lines 108-117)
        requestJson["title"] = self.safeString(userName)
        requestJson["body"] = self.safeString(truncatedMessage)
        requestJson["receiverKey"] = self.safeString(model.uid)
        requestJson["user_name"] = self.safeString(userName)
        requestJson["photo"] = self.safeString(profilePic)
        requestJson["currentDateTimeString"] = self.safeString(model.time)
        if !deviceType.isEmpty {
            let normalizedSender = normalizedSenderDeviceTypeForNotification(deviceType)
            requestJson["deviceType"] = self.safeString(normalizedSender)
        }
        requestJson["bodyKey"] = Constant.chatting
        requestJson["click_action"] = "OPEN_ACTIVITY_1"
        requestJson["icon"] = "notification_icon"
        
        // Message fields (matching Android lines 118-144)
        requestJson["uid"] = self.safeString(model.uid)
        requestJson["message"] = self.safeString(truncatedMessage)
        requestJson["time"] = self.safeString(model.time)
        requestJson["document"] = self.safeString(model.document)
        requestJson["dataType"] = self.safeString(model.dataType)
        requestJson["extension"] = self.safeString(model.fileExtension ?? "")
        requestJson["name"] = self.safeString(model.name ?? "")
        requestJson["phone"] = self.safeString(model.phone ?? "")
        requestJson["miceTiming"] = self.safeString(model.miceTiming ?? "")
        requestJson["micPhoto"] = self.safeString(model.micPhoto ?? "")
        requestJson["userName"] = self.safeString(userName)
        requestJson["replytextData"] = ""
        requestJson["replyKey"] = ""
        requestJson["replyType"] = ""
        requestJson["replyOldData"] = ""
        requestJson["replyCrtPostion"] = ""
        requestJson["modelId"] = self.safeString(model.id)
        requestJson["receiverUid"] = self.safeString(model.receiverUid)
        requestJson["forwaredKey"] = ""
        requestJson["groupName"] = ""
        requestJson["docSize"] = self.safeString(model.docSize ?? "")
        requestJson["fileName"] = self.safeString(model.fileName ?? "")
        requestJson["thumbnail"] = self.safeString(model.thumbnail ?? "")
        requestJson["fileNameThumbnail"] = self.safeString(model.fileNameThumbnail ?? "")
        requestJson["caption"] = self.safeString(model.caption ?? "")
        requestJson["notification"] = 1
        requestJson["currentDate"] = self.safeString(model.currentDate ?? "")
        requestJson["senderTokenReplyPower"] = self.safeString(myFcmToken)
        requestJson["group_members"] = groupMembers // Send as array (matching Android line 145)
        requestJson["timestamp"] = Date().timeIntervalSince1970
        requestJson["imageWidthDp"] = self.safeString(model.imageWidth ?? "") // Note: Android uses imageWidthDp
        requestJson["imageHeightDp"] = self.safeString(model.imageHeight ?? "") // Note: Android uses imageHeightDp
        requestJson["aspectRatio"] = self.safeString(model.aspectRatio ?? "")
        requestJson["selectionCount"] = self.safeString(model.selectionCount ?? "1")
        
        // Convert selectionBunch to JSON array if available
        if let selectionBunch = model.selectionBunch, !selectionBunch.isEmpty {
            let selectionBunchArray = selectionBunch.map { bunch in
                ["imgUrl": bunch.imgUrl, "fileName": bunch.fileName]
            }
            requestJson["selectionBunch"] = selectionBunchArray
        } else {
            requestJson["selectionBunch"] = []
        }

        // #16d: the backend copies a group message into each member's 1:1 chat (Firebase);
        // send the same 1:1 message to each member through the inbox as well.
        sendGroupToMembersThroughInbox(model: model, userName: userName, groupMembers: groupMembers)
        
        E2EPush.sealGroup(&requestJson)   // #18d: content only end-to-end encrypted, per member
        print("📲 [GROUP_NOTIFICATION] Request JSON for modelId: \(model.id)")
        print("📲 [GROUP_NOTIFICATION] Group members count: \(groupMembers.count)")
        print("📲 [GROUP_NOTIFICATION] Group members structure: \(groupMembers)")
        print("📲 [GROUP_NOTIFICATION] Access token fields set to FCM token: \(myFcmToken.isEmpty ? "EMPTY" : "\(myFcmToken.prefix(20))...")")
        
        // Send POST request (matching Android NotificationApiHelper.handleGroupNotification)
        let endpoint = Constant.baseURL + "EmojiController/end_notification_api_group"
        
        guard let url = URL(string: endpoint) else {
            print("🚫 [GROUP_NOTIFICATION] Invalid URL: \(endpoint) for modelId: \(model.id)")
            return
        }
        
        var request = URLRequest(url: url)
        request.addEnclosureSession()
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: requestJson)
            print("📲 [GROUP_NOTIFICATION] Request body serialized successfully for modelId: \(model.id)")
        } catch {
            print("🚫 [GROUP_NOTIFICATION] Failed to serialize JSON for modelId: \(model.id), error: \(error.localizedDescription)")
            return
        }
        
        print("📲 [GROUP_NOTIFICATION] Sending POST request to: \(endpoint) for modelId: \(model.id)")
        print("📲 [GROUP_NOTIFICATION] Request URL: \(url.absoluteString)")
        
        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error = error {
                print("🚫 [GROUP_NOTIFICATION] Network error for modelId: \(model.id), error: \(error.localizedDescription)")
                return
            }
            
            if let httpResponse = response as? HTTPURLResponse {
                let statusCode = httpResponse.statusCode
                let responseBody = data != nil ? String(data: data!, encoding: .utf8) ?? "" : ""
                
                if (200...299).contains(statusCode) {
                    print("✅ [GROUP_NOTIFICATION] SUCCESS for modelId: \(model.id)")
                    print("✅ [GROUP_NOTIFICATION] Status Code: \(statusCode)")
                    print("✅ [GROUP_NOTIFICATION] Response Body: \(responseBody.isEmpty ? "(empty)" : responseBody)")
                    print("✅ [GROUP_NOTIFICATION] ===== END end_notification_api_group (SUCCESS) =====")
                } else {
                    print("🚫 [GROUP_NOTIFICATION] HTTP ERROR for modelId: \(model.id)")
                    print("🚫 [GROUP_NOTIFICATION] Status Code: \(statusCode)")
                    print("🚫 [GROUP_NOTIFICATION] Response Body: \(responseBody.isEmpty ? "(empty)" : responseBody)")
                    print("🚫 [GROUP_NOTIFICATION] ===== END end_notification_api_group (ERROR) =====")
                }
            } else {
                print("🚫 [GROUP_NOTIFICATION] Invalid HTTP response for modelId: \(model.id)")
                print("🚫 [GROUP_NOTIFICATION] ===== END end_notification_api_group (ERROR) =====")
            }
        }.resume()
    }
    
    // MARK: - Get Access Token (matching Android Accesstoken.getAccessToke())
    private func getAccessToken(completion: @escaping (String?) -> Void) {
        // The server mints FCM tokens itself now; the app no longer has the key.
        completion("server-side")
    }
    
    // MARK: - Helper: Truncate to Words (matching Android truncateToWords)
    private func truncateToWords(_ text: String, maxWords: Int) -> String {
        let words = text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        if words.count <= maxWords {
            return text
        }
        return words.prefix(maxWords).joined(separator: " ")
    }
    
    // MARK: - Helper: Safe String (matching Android safeString)
    private func safeString(_ value: String?) -> String {
        guard let value = value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ""
        }
        return value
    }
    
    // MARK: - Helper Methods
    private func getMimeType(filePath: String) -> String? {
        let fileExtension = (filePath as NSString).pathExtension.lowercased()
        switch fileExtension {
        case "jpg", "jpeg":
            return "image/jpeg"
        case "png":
            return "image/png"
        case "mp4":
            return "video/mp4"
        case "pdf":
            return "application/pdf"
        case "mp3":
            return "audio/mpeg"
        default:
            return nil
        }
    }
}

/// WhatsApp model: chats live only on the phones and travel end-to-end encrypted through the
/// inbox. The PHP chat endpoints only need who/when/type (chat list, message limit), so the
/// content never goes to them: text, shared contact details, files and media links (which
/// carry the media key) are sent empty. Same rule as Android Utils/ApiAuth.
private struct MetaOnlyForm {
    let form: MultipartFormData
    static let content: Set<String> = ["message", "name", "phone", "upload_docs", "document", "thumbnail",
                                       "fileNameThumbnail", "caption", "replytextData", "replyOldData"]

    func append(_ data: Data, withName name: String) {
        form.append(Self.content.contains(name) ? Data() : data, withName: name)
    }

    func append(_ fileURL: URL, withName name: String, fileName: String, mimeType: String) {
        append(Data(), withName: name)
    }
}

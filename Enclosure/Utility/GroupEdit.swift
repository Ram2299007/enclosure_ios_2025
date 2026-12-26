//
//  GroupEdit.swift
//  Enclosure
//
//  Changing one of my groups (a broadcast list: each member gets my group messages in their chat
//  with me), as Android (GroupEdit.java) and Enclosure Web: add members, remove a member, rename,
//  change or remove the photo. Only the group's creator may; the server checks (403 otherwise).
//  A group message asks the server for the members each time it is sent, so a change counts from
//  the next message on.
//

import Foundation
import UIKit
import Alamofire

enum GroupEdit {

    /// ok = the server applied it; message for the user when not; data = the server's "data".
    typealias Done = (_ ok: Bool, _ message: String, _ data: [String: Any]?) -> Void

    /// add_member_in_group: data["added"] = the uids added (members and unknown users are skipped).
    static func addMembers(groupId: String, uids: [String], done: @escaping Done) {
        post("add_member_in_group", [
            "group_id": groupId,
            "invited_friend_list": json(uids.map { ["friend_id": $0] }),
        ], fallback: "Could not add them", done: done)
    }

    /// remove_member_from_group: they no longer get my group messages.
    static func removeMember(groupId: String, uid: String, done: @escaping Done) {
        post("remove_member_from_group", [
            "group_id": groupId,
            "delete_friend_list": json([["friend_id": uid]]),
        ], fallback: "Could not remove them", done: done)
    }

    /// update_group_info: a new name (at most 50 characters), and a new photo, or no photo (removeIcon);
    /// with neither the photo stays. data["group_name"] / data["group_icon"] = what the group has now.
    static func update(groupId: String, name: String, icon: UIImage?, removeIcon: Bool, done: @escaping Done) {
        let uid = Constant.SenderIdMy
        let jpeg = icon.flatMap { resized($0, longer: 1024).jpegData(compressionQuality: 0.85) }
        EnclosureAF.upload(
            multipartFormData: { form in
                form.append(Data(uid.utf8), withName: "uid")
                form.append(Data(groupId.utf8), withName: "group_id")
                form.append(Data(name.trimmingCharacters(in: .whitespacesAndNewlines).utf8), withName: "group_name")
                if let jpeg = jpeg {
                    form.append(jpeg, withName: "group_icon", fileName: "group.jpg", mimeType: "image/jpeg")
                } else if removeIcon {
                    form.append(Data("1".utf8), withName: "remove_icon")
                }
            },
            to: Constant.baseURL + "update_group_info",
            method: .post
        )
        .responseData {
            answer(path: "update_group_info", $0, fallback: "Could not save the group") { ok, message, data in
                if ok {
                    // the group's chat screen header shows the new name / photo
                    NotificationCenter.default.post(name: GroupEdit.changed, object: nil, userInfo: [
                        "groupId": groupId,
                        "name": (data?["group_name"] as? String) ?? name.trimmingCharacters(in: .whitespacesAndNewlines),
                        "icon": (data?["group_icon"] as? String) ?? ""
                    ])
                }
                done(ok, message, data)
            }
        }
    }

    /** Posted after a rename or photo change; userInfo: groupId, name, icon ("" = no photo). */
    static let changed = Notification.Name("GroupEditChanged")

    private static func post(_ path: String, _ fields: [String: String], fallback: String, done: @escaping Done) {
        var params = fields
        params["uid"] = Constant.SenderIdMy
        EnclosureAF.request(Constant.baseURL + path, method: .post, parameters: params, encoding: URLEncoding.default)
            .responseData { answer(path: path, $0, fallback: fallback, done: done) }
    }

    private static func answer(path: String, _ response: AFDataResponse<Data>, fallback: String, done: @escaping Done) {
        var ok = false
        var message = fallback
        var data: [String: Any]?
        switch response.result {
        case .success(let body):
            if let j = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] {
                let code = "\(j["error_code"] ?? "")"
                let msg = j["message"] as? String ?? ""
                ok = code == "200"
                message = ok ? msg : (msg.isEmpty ? fallback : msg)
                data = j["data"] as? [String: Any]
                print("[GroupEdit] \(path) -> \(code) \(msg) \(data ?? [:])")
            }
        case .failure:
            message = fallback + " (no connection)"
        }
        DispatchQueue.main.async { done(ok, message, data) }
    }

    private static func json(_ v: Any) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: v), let s = String(data: d, encoding: .utf8) else { return "[]" }
        return s
    }

    private static func resized(_ image: UIImage, longer: CGFloat) -> UIImage {
        let l = max(image.size.width, image.size.height)
        guard l > longer else { return image }
        let f = longer / l
        let size = CGSize(width: (image.size.width * f).rounded(), height: (image.size.height * f).rounded())
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }
}

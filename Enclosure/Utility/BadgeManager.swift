//
//  BadgeManager.swift
//  Enclosure
//
//  Badge count management for app icon and notification sync
//

import Foundation
import UIKit
import UserNotifications

/// Manages app icon badge count and syncs with Firebase notification counts
class BadgeManager {
    static let shared = BadgeManager()
    
    // App Group for sharing badge count between app and extensions
    private let appGroupID = "group.com.enclosure.data"
    private let badgeCountKey = "badgeCount"
    
    private var sharedDefaults: UserDefaults? {
        return UserDefaults(suiteName: appGroupID)
    }
    
    private init() {}
    
    // MARK: - App Icon Badge Management
    
    /// Get current app icon badge count
    func getCurrentBadgeCount() -> Int {
        return UIApplication.shared.applicationIconBadgeNumber
    }
    
    /// Set app icon badge count
    func setBadgeCount(_ count: Int) {
        let finalCount = max(0, count)
        
        DispatchQueue.main.async {
            UIApplication.shared.applicationIconBadgeNumber = finalCount
            NSLog("📱 [BadgeManager] Badge count set to: \(finalCount)")
        }
        
        // Store in App Group so Notification Service Extension can access it
        sharedDefaults?.set(finalCount, forKey: badgeCountKey)
        NSLog("📱 [BadgeManager] Badge count stored in App Group: \(finalCount)")
    }
    
    /// Increment badge count by 1 (called when new notification arrives)
    func incrementBadge() {
        let current = getCurrentBadgeCount()
        setBadgeCount(current + 1)
        NSLog("📱 [BadgeManager] Badge incremented: \(current) -> \(current + 1)")
    }
    
    /// Decrement badge count by 1 (called when notification is dismissed)
    func decrementBadge() {
        let current = getCurrentBadgeCount()
        if current > 0 {
            setBadgeCount(current - 1)
            NSLog("📱 [BadgeManager] Badge decremented: \(current) -> \(current - 1)")
        }
    }
    
    /// Decrement badge by specific count (when opening chat with multiple unread)
    func decrementBadge(by count: Int) {
        let current = getCurrentBadgeCount()
        let newCount = max(0, current - count)
        setBadgeCount(newCount)
        NSLog("📱 [BadgeManager] Badge decremented by \(count): \(current) -> \(newCount)")
    }
    
    /// Calculate total badge from all chat notification counts
    func calculateTotalBadgeFromChats(chatList: [UserActiveContactModel]) {
        let total = chatList.reduce(0) { $0 + $1.notification }
        setBadgeCount(total)
        NSLog("📱 [BadgeManager] Total badge calculated from \(chatList.count) chats: \(total)")
    }
    
    /// Clear all badges (when app opens or user manually clears)
    func clearBadge() {
        setBadgeCount(0)
        NSLog("📱 [BadgeManager] Badge cleared")
    }
    
    // MARK: - Chat unread count
    
    /// The chat was opened: its unread messages no longer count toward the app badge
    /// This is called when user opens a chat to reset unread count
    func clearNotificationCount(forUserUid userUid: String, currentUserUid: String, previousCount: Int) {
        // #16h-4: unread counts come from the chat list (server); only the app badge is local.
        guard !userUid.isEmpty else { return }
        decrementBadge(by: previousCount)
    }
    
// MARK: - Notification Center Integration
    
    /// Sync badge when notification is dismissed/removed
    func handleNotificationDismissed(withIdentifier identifier: String) {
        NSLog("📱 [BadgeManager] Notification dismissed: \(identifier)")
        
        // Decrement badge by 1
        decrementBadge()
        
        // Optionally: Parse identifier to get user UID and update Firebase
        // Format: "chat_notification_{senderUid}"
        if identifier.hasPrefix("chat_notification_") {
            let senderUid = identifier.replacingOccurrences(of: "chat_notification_", with: "")
            NSLog("📱 [BadgeManager] Chat notification dismissed for user: \(senderUid)")
            
            // Note: We don't clear Firebase count here because user didn't read the message
            // Only clear when user actually opens the chat
        }
    }
    
    /// Handle when all notifications are dismissed
    func handleAllNotificationsDismissed() {
        NSLog("📱 [BadgeManager] All notifications dismissed")
        clearBadge()
    }
    
    // MARK: - App Lifecycle Integration
    
    /// Called when app becomes active - sync badge with actual notification count
    func syncBadgeWithNotificationCenter() {
        UNUserNotificationCenter.current().getDeliveredNotifications { notifications in
            let chatNotifications = notifications.filter { notification in
                let bodyKey = notification.request.content.userInfo["bodyKey"] as? String
                return bodyKey == "chatting"
            }
            
            let count = chatNotifications.count
            NSLog("📱 [BadgeManager] Syncing badge with delivered notifications: \(count)")
            
            // Also check App Group stored value
            let storedCount = self.sharedDefaults?.integer(forKey: self.badgeCountKey) ?? 0
            NSLog("📱 [BadgeManager] App Group stored badge: \(storedCount)")
            
            // Use whichever is higher (delivered notifications or stored count)
            let finalCount = max(count, storedCount)
            
            DispatchQueue.main.async {
                self.setBadgeCount(finalCount)
            }
        }
    }
    
}

//
//  EnclosureTests.swift
//  EnclosureTests
//
//  Created by Ram Lohar on 14/03/25.
//

import XCTest
import SwiftUI
import UIKit
@testable import Enclosure

final class EnclosureTests: XCTestCase {

    override func setUpWithError() throws {
        // Put setup code here. This method is called before the invocation of each test method in the class.
    }

    override func tearDownWithError() throws {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
    }

    func testExample() throws {
        // This is an example of a functional test case.
        // Use XCTAssert and related functions to verify your tests produce the correct results.
        // Any test you write for XCTest can be annotated as throws and async.
        // Mark your test throws to produce an unexpected failure when your test encounters an uncaught error.
        // Mark your test async to allow awaiting for asynchronous code to complete. Check the results with assertions afterwards.
    }

    func testPerformanceExample() throws {
        // This is an example of a performance test case.
        self.measure {
            // Put the code you want to measure the time of here.
        }
    }


    /// Group voice call screen: 1:1 voice design + names I saved (chat list). Writes a PNG.
    func testGroupVoiceCallScreen() throws {
        var chats: [UserActiveContactModel] = []
        let got = expectation(description: "chats")
        ChatCacheManager.shared.fetchChats { chats = $0; got.fulfill() }
        wait(for: [got], timeout: 5)
        let saved = Dictionary(chats.map { ($0.uid, $0.fullName) }, uniquingKeysWith: { a, _ in a })
        print("GROUPCALLTEST saved names: \(saved)")
        let ids = Array(saved.keys.filter { $0 != "1" }.sorted().prefix(2))
        XCTAssertEqual(ids.count, 2, "need two chats in the simulator's chat list")

        let model = GroupCallController(callRoomId: "test-room", myPeerId: "test-peer", video: false, others: [])
        model.members.append(GroupCallController.Member(id: ids[0], name: "Own Name A", photo: ""))
        model.members.append(GroupCallController.Member(id: ids[1], name: "Own Name B", photo: ""))
        let renamed = expectation(description: "renamed")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { renamed.fulfill() }
        wait(for: [renamed], timeout: 3)
        for m in model.members where !m.id.isEmpty {
            print("GROUPCALLTEST member \(m.id) -> \(m.name)")
            XCTAssertEqual(m.name, saved[m.id], "group call should show the saved name")
        }

        let host = UIHostingController(rootView: GroupCallView(model: model))
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 10
        window.rootViewController = host
        window.makeKeyAndVisible()
        let shown = expectation(description: "render")
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { shown.fulfill() }
        wait(for: [shown], timeout: 8)
        let img = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("group_voice_call.png")
        try img.pngData()!.write(to: url)
        print("GROUPCALLTEST png \(url.path)")
        let att = XCTAttachment(image: img); att.name = "group_voice_call"; att.lifetime = .keepAlways; add(att)
        let names = XCTAttachment(string: "saved=\(saved)\nmembers=\(model.members.map { "\($0.id)=\($0.name)" })")
        names.name = "names"; names.lifetime = .keepAlways; add(names)
        window.isHidden = true
    }

}

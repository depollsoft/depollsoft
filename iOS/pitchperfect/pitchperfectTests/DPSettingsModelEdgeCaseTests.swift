import XCTest
@testable import pitchperfect

// MARK: - DPSettingsModel Additional Tests

final class DPSettingsModelEdgeCaseTests: XCTestCase {
    private var originalWakeLock: Any?
    private var originalToggleNotes: Any?

    override func setUp() {
        super.setUp()
        let defaults = UserDefaults.standard
        originalWakeLock = defaults.object(forKey: wakeLockKey)
        originalToggleNotes = defaults.object(forKey: toggleNoteKey)
    }

    override func tearDown() {
        DPSettingsModel.sharedInstance.detachFromFirestore()
        let defaults = UserDefaults.standard
        defaults.set(originalWakeLock, forKey: wakeLockKey)
        defaults.set(originalToggleNotes, forKey: toggleNoteKey)
        super.tearDown()
    }
    
    // MARK: - Rapid Toggle Tests
    
    func testRapidWakeLockToggle() {
        let model = DPSettingsModel.sharedInstance
        let initial = model.wakeLock
        
        for _ in 0..<20 {
            model.wakeLock.toggle()
        }
        
        // After even number of toggles, should be back to initial
        XCTAssertEqual(model.wakeLock, initial)
    }
    
    func testRapidToggleNotesToggle() {
        let model = DPSettingsModel.sharedInstance
        let initial = model.toggleNotes
        
        for _ in 0..<20 {
            model.toggleNotes.toggle()
        }
        
        // After even number of toggles, should be back to initial
        XCTAssertEqual(model.toggleNotes, initial)
    }
    
    // MARK: - Concurrent Access Tests
    
    func testConcurrentWakeLockAccess() {
        let model = DPSettingsModel.sharedInstance
        let expectation = self.expectation(description: "concurrent access")
        expectation.expectedFulfillmentCount = 10
        
        for _ in 0..<10 {
            DispatchQueue.global().async {
                model.wakeLock = true
                _ = model.wakeLock
                model.wakeLock = false
                expectation.fulfill()
            }
        }
        
        waitForExpectations(timeout: 5.0)
    }
    
    func testConcurrentToggleNotesAccess() {
        let model = DPSettingsModel.sharedInstance
        let expectation = self.expectation(description: "concurrent access")
        expectation.expectedFulfillmentCount = 10
        
        for _ in 0..<10 {
            DispatchQueue.global().async {
                model.toggleNotes = true
                _ = model.toggleNotes
                model.toggleNotes = false
                expectation.fulfill()
            }
        }
        
        waitForExpectations(timeout: 5.0)
    }
    
    /// NotificationCenter makes a background poster wait for every main-queue
    /// observer, so a setting changed off the main thread used to hang for as
    /// long as the main thread was busy (CI saw 24 s). It now returns at once
    /// and the change is announced on the main thread.
    func testASettingChangedOffTheMainThreadDoesntWaitForTheMainThread() {
        let model = DPSettingsModel.sharedInstance
        var announcedOnMain: Bool?
        let token = NotificationCenter.default.addObserver(
            forName: .settingsChanged, object: model, queue: nil
        ) { _ in if announcedOnMain == nil { announcedOnMain = Thread.isMainThread } }
        defer { NotificationCenter.default.removeObserver(token) }
        let observer = NotificationCenter.default.addObserver(
            forName: .settingsChanged, object: model, queue: .main
        ) { _ in }
        defer { NotificationCenter.default.removeObserver(observer) }

        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            model.toggleNotes = true
            done.signal()
        }
        // Keep the main thread busy; the background setter must not wait for it.
        XCTAssertEqual(done.wait(timeout: .now() + 2), .success)
        let announced = expectation(description: "announced")
        DispatchQueue.main.async { announced.fulfill() }
        wait(for: [announced], timeout: 2)
        XCTAssertEqual(announcedOnMain, true)
        model.toggleNotes = false
    }

    // MARK: - Notification Name Tests
    
    func testSettingsChangedNotificationNameConstant() {
        XCTAssertEqual(DPSettingsModel.settingsChangedNotificationName, 
                      Notification.Name("pitchPerfect.settingsChanged"))
    }
    
    func testSettingsChangedNotificationNameMatchesExtension() {
        XCTAssertEqual(DPSettingsModel.settingsChangedNotificationName, 
                      Notification.Name.settingsChanged)
    }
    
    // MARK: - Shared Instance Behavior
    
    func testChangesToSharedInstancePersist() {
        let instance1 = DPSettingsModel.sharedInstance
        instance1.wakeLock = true
        
        let instance2 = DPSettingsModel.sharedInstance
        XCTAssertTrue(instance2.wakeLock)
        
        instance2.wakeLock = false
        XCTAssertFalse(instance1.wakeLock)
    }
    
    // MARK: - Detach Firestore Tests
    
    func testDetachFromFirestoreIsIdempotent() {
        let model = DPSettingsModel.sharedInstance

        for _ in 0..<10 {
            model.detachFromFirestore()
        }

        // Should be safe to modify settings after detach
        model.wakeLock = true
        XCTAssertTrue(model.wakeLock)
        
        model.detachFromFirestore()
        
        // Should still be able to modify
        model.wakeLock = false
        XCTAssertFalse(model.wakeLock)
    }
    
    // MARK: - Notification Object Tests
    
    func testWakeLockNotificationIncludesSelf() {
        let model = DPSettingsModel.sharedInstance
        
        let expectation = self.expectation(description: "notification")
        var receivedObject: Any?
        
        let token = NotificationCenter.default.addObserver(
            forName: DPSettingsModel.settingsChangedNotificationName,
            object: model,
            queue: nil
        ) { notification in
            receivedObject = notification.object
            expectation.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(token) }
        
        model.wakeLock.toggle()
        
        waitForExpectations(timeout: 10)
        XCTAssertTrue(receivedObject as AnyObject === model)
    }
    
    func testToggleNotesNotificationIncludesSelf() {
        let model = DPSettingsModel.sharedInstance
        
        let expectation = self.expectation(description: "notification")
        var receivedObject: Any?
        
        let token = NotificationCenter.default.addObserver(
            forName: DPSettingsModel.settingsChangedNotificationName,
            object: model,
            queue: nil
        ) { notification in
            receivedObject = notification.object
            expectation.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(token) }
        
        model.toggleNotes.toggle()
        
        waitForExpectations(timeout: 10)
        XCTAssertTrue(receivedObject as AnyObject === model)
    }
}

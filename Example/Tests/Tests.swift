import XCTest
import StoreKit
@testable import DingYue_iOS_SDK

class Tests: XCTestCase {

    private var originalReceiptURLProvider: (() -> URL?)!
    private var originalReceiptRefresher: (() async -> Bool)!
    private var originalFirstReceiptValidator: ((String, SKProduct, @escaping FirstReceiptCompletion) -> Void)!
    private var originalRecoverReceiptValidator: ((String, @escaping RecoverReceiptCompletion) -> Void)!
    private var tempDirectoryURL: URL!

    override func setUp() {
        super.setUp()
        let facade = DYMIAPFacadeManager.shared
        originalReceiptURLProvider = facade.receiptURLProvider
        originalReceiptRefresher = facade.receiptRefresher
        originalFirstReceiptValidator = facade.firstReceiptValidator
        originalRecoverReceiptValidator = facade.recoverReceiptValidator

        tempDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("DingYueSDKTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDirectoryURL, withIntermediateDirectories: true)
    }

    override func tearDown() {
        let facade = DYMIAPFacadeManager.shared
        facade.receiptURLProvider = originalReceiptURLProvider
        facade.receiptRefresher = originalReceiptRefresher
        facade.firstReceiptValidator = originalFirstReceiptValidator
        facade.recoverReceiptValidator = originalRecoverReceiptValidator

        if let tempDirectoryURL = tempDirectoryURL {
            try? FileManager.default.removeItem(at: tempDirectoryURL)
        }
        super.tearDown()
    }

    func testGetReceiptRefreshesWhenFileMissing() async {
        let receiptURL = tempDirectoryURL.appendingPathComponent("sandboxReceipt")
        let expectedData = Data("refreshed-receipt-payload".utf8)
        var refreshCount = 0

        let facade = DYMIAPFacadeManager.shared
        facade.receiptURLProvider = { receiptURL }
        facade.receiptRefresher = {
            refreshCount += 1
            try? expectedData.write(to: receiptURL)
            return true
        }

        let receipt = await facade.getReceipt()
        XCTAssertEqual(refreshCount, 1)
        XCTAssertEqual(receipt, expectedData.base64EncodedString())
    }

    func testGetReceiptRefreshesWhenFileEmpty() async {
        let receiptURL = tempDirectoryURL.appendingPathComponent("emptyReceipt")
        try? Data().write(to: receiptURL)
        let expectedData = Data("non-empty-receipt".utf8)
        var refreshCount = 0

        let facade = DYMIAPFacadeManager.shared
        facade.receiptURLProvider = { receiptURL }
        facade.receiptRefresher = {
            refreshCount += 1
            try? expectedData.write(to: receiptURL)
            return true
        }

        let receipt = await facade.getReceipt()
        XCTAssertEqual(refreshCount, 1)
        XCTAssertEqual(receipt, expectedData.base64EncodedString())
    }

    func testGetReceiptReturnsExistingWithoutRefresh() async {
        let receiptURL = tempDirectoryURL.appendingPathComponent("existingReceipt")
        let existingData = Data("existing-receipt".utf8)
        try? existingData.write(to: receiptURL)
        var refreshCount = 0

        let facade = DYMIAPFacadeManager.shared
        facade.receiptURLProvider = { receiptURL }
        facade.receiptRefresher = {
            refreshCount += 1
            return true
        }

        let receipt = await facade.getReceipt()
        XCTAssertEqual(refreshCount, 0)
        XCTAssertEqual(receipt, existingData.base64EncodedString())
    }

    func testHandleStoreKit2RestoreMissingReceiptCallsBackOnMainThread() {
        let missingURL = tempDirectoryURL.appendingPathComponent("missingReceipt")
        let facade = DYMIAPFacadeManager.shared
        facade.receiptURLProvider = { missingURL }
        facade.receiptRefresher = { false }

        let expectation = expectation(description: "restore missing receipt callback on main thread")
        DispatchQueue.global(qos: .userInitiated).async {
            facade.handleStoreKit2RestoreResult(hasValidTransactions: true, verificationErrors: []) { receipt, response, error in
                XCTAssertTrue(Thread.isMainThread)
                XCTAssertNil(receipt)
                XCTAssertNil(response)
                XCTAssertEqual(error?.code, 103)
                XCTAssertEqual(error?.dymCode, .noReceipt)
                expectation.fulfill()
            }
        }
        wait(for: [expectation], timeout: 5.0)
    }

    func testHandleStoreKit2RestoreRetriesAfterStaleReceiptFailureOnMainThread() {
        let receiptURL = tempDirectoryURL.appendingPathComponent("staleReceipt")
        let staleData = Data("stale-receipt".utf8)
        let freshData = Data("fresh-receipt".utf8)
        try? staleData.write(to: receiptURL)

        var validationReceipts: [String] = []
        var refreshCount = 0

        let facade = DYMIAPFacadeManager.shared
        facade.receiptURLProvider = { receiptURL }
        facade.receiptRefresher = {
            refreshCount += 1
            try? freshData.write(to: receiptURL)
            return true
        }
        facade.recoverReceiptValidator = { receipt, completion in
            validationReceipts.append(receipt)
            DispatchQueue.global(qos: .utility).async {
                if receipt == staleData.base64EncodedString() {
                    completion(nil, DYMError(code: .failed, message: "stale receipt"))
                } else {
                    completion(["subscribledObject": []], nil)
                }
            }
        }

        let expectation = expectation(description: "restore retries stale receipt and completes on main thread")
        facade.handleStoreKit2RestoreResult(hasValidTransactions: true, verificationErrors: []) { receipt, response, error in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertNil(error)
            XCTAssertEqual(receipt, freshData.base64EncodedString())
            XCTAssertNotNil(response)
            XCTAssertEqual(refreshCount, 1)
            XCTAssertEqual(validationReceipts, [staleData.base64EncodedString(), freshData.base64EncodedString()])
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 5.0)
    }

    func testHandleStoreKit2PurchaseCancelledAndPendingCallBackOnMainThread() {
        let facade = DYMIAPFacadeManager.shared

        let cancelExpectation = expectation(description: "userCancelled callback on main thread")
        let pendingExpectation = expectation(description: "pending callback on main thread")

        DispatchQueue.global(qos: .userInitiated).async {
            facade.handleStoreKit2PurchaseResult(.userCancelled) { result, response in
                XCTAssertTrue(Thread.isMainThread)
                XCTAssertNil(response)
                if case .failure(let error) = result {
                    XCTAssertEqual(error.dymCode, .paymentCancelled)
                } else {
                    XCTFail("Expected failure for userCancelled")
                }
                cancelExpectation.fulfill()
            }

            facade.handleStoreKit2PurchaseResult(.pending) { result, response in
                XCTAssertTrue(Thread.isMainThread)
                XCTAssertNil(response)
                if case .failure(let error) = result {
                    XCTAssertEqual(error.dymCode, .paymentCancelled)
                } else {
                    XCTFail("Expected failure for pending")
                }
                pendingExpectation.fulfill()
            }
        }

        wait(for: [cancelExpectation, pendingExpectation], timeout: 5.0)
    }

    func testProgressViewAndControllerRunOnMainFromBackgroundThread() {
        let rootVC = UIViewController()
        rootVC.loadViewIfNeeded()

        let showExpectation = expectation(description: "ProgressView show/stop from background thread")
        let paywallExpectation = expectation(description: "DYMPayWallController.runOnMain from background thread")
        let guideExpectation = expectation(description: "DYMGuideController.runOnMain from background thread")

        DispatchQueue.global(qos: .userInitiated).async {
            ProgressView.show(rootViewConroller: rootVC)
            ProgressView.stop()
            DispatchQueue.main.async {
                XCTAssertFalse(ProgressView.shared.activity.isAnimating)
                XCTAssertNil(ProgressView.shared.progressView.superview)
                showExpectation.fulfill()
            }

            DYMPayWallController.runOnMain {
                XCTAssertTrue(Thread.isMainThread)
                paywallExpectation.fulfill()
            }

            DYMGuideController.runOnMain {
                XCTAssertTrue(Thread.isMainThread)
                guideExpectation.fulfill()
            }
        }

        wait(for: [showExpectation, paywallExpectation, guideExpectation], timeout: 5.0)
    }
}

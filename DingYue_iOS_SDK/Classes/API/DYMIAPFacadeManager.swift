//
//  DYMIAPFacadeManager.swift
//  DingYue_iOS_SDK
//
//  Created by 王勇 on 2025/8/6.
//

import UIKit
import StoreKit

class DYMIAPFacadeManager: NSObject {
    
    // MARK: - Type Aliases (与 V1 保持一致)
    public typealias PaywallCompletion = (_ products: [DYMProductModel]?,_ error: DYMError?) -> Void
    public typealias PurchaseCompletion = (_ purchase: DYMPurchaseResult,_ receiptVerifyMobileResponse:[String:Any]?) -> Void
    public typealias RestoreCompletion = (_ receipt: String?,_ receiptVerifyMobileResponse:[String:Any]?,_ error: DYMError?) -> Void
    
    // MARK: - Version Detection
    private var _shouldUseStoreKit2: Bool = false
    
    /// 更新 StoreKit 版本配置
    /// - Parameter useStoreKit2: 是否使用 StoreKit 2
    public func updateStoreKitVersion(_ useStoreKit2: Bool) {
        _shouldUseStoreKit2 = useStoreKit2
        DYMLogManager.logMessage("DYMIAPFacadeManager: StoreKit version updated to \(useStoreKit2 ? "StoreKit 2" : "StoreKit 1")")
    }
    
    private var shouldUseStoreKit2: Bool {
        return _shouldUseStoreKit2
    }
    
    // MARK: - Testability Hooks (internal, defaults to production implementations)
    var receiptURLProvider: () -> URL? = { Bundle.main.appStoreReceiptURL }
    var receiptRefresher: () async -> Bool = {
        if #available(iOS 15.0, macOS 12.0, watchOS 8.0, tvOS 15.0, *) {
            return await ReceiptRefreshHelper.refresh()
        }
        return false
    }
    var firstReceiptValidator: (_ receipt: String, _ product: SKProduct, _ completion: @escaping FirstReceiptCompletion) -> Void = { receipt, product, completion in
        DYMobileSDK.validateReceiptFirst(receipt, for: product, completion: completion)
    }
    var recoverReceiptValidator: (_ receipt: String, _ completion: @escaping RecoverReceiptCompletion) -> Void = { receipt, completion in
        DYMobileSDK.validateReceiptRecover(receipt, completion: completion)
    }

    // MARK: - Singleton
    static let shared = DYMIAPFacadeManager()
    
    override private init() { 
        super.init() 
        // 初始化时同步 productQuantity 到 V1 和 V2
        DYMIAPManager.shared.productQuantity = productQuantity
        if #available(iOS 15.0, macOS 12.0, watchOS 8.0, tvOS 15.0, *) {
            DYMIAPManagerV2.shared.productQuantity = productQuantity
        }
    }
    
 
    
    // MARK: - Observer Management
    /// 启动购买监听器（与 V1 保持一致）
    public func startObserverPurchase() {
        DYMLogManager.logMessage("DYMIAPFacadeManager: startObserverPurchase called")
        
        // 根据版本选择启动相应的监听器
        if shouldUseStoreKit2 {
            if #available(iOS 15.0, macOS 12.0, watchOS 8.0, tvOS 15.0, *) {
                // 启动 V2 的监听器
                DYMIAPManagerV2.shared.startTransactionListener()
            }
        } else {
            // 启动 V1 的监听器
            DYMIAPManager.shared.startObserverPurchase()
        }
    }
    
    
    
    // MARK: - Product Request
    public func requestProducts(identifiers: Set<String>?, completion: @escaping PaywallCompletion) {
        if shouldUseStoreKit2 {
            // 使用 StoreKit 2
            if #available(iOS 15.0, macOS 12.0, watchOS 8.0, tvOS 15.0, *) {
                let productIdentifiers = identifiers ?? Set<String>()
                DYMIAPManagerV2.shared.requestProducts(productIdentifiers: productIdentifiers) { products, error in
                    if let products = products {
                        // 将 StoreKit 2 的 Product 转换为 DYMProductModel
                        let dymProducts = products.map { self.convertToDYMProductModel(from: $0) }
                        self.dispatchOnMain {
                            completion(dymProducts, nil)
                        }
                    } else {
                        let dymError = DYMError(code: 500, message: error?.localizedDescription ?? "Unknown error")
                        self.dispatchOnMain {
                            completion(nil, dymError)
                        }
                    }
                }
            } else {
                DYMIAPManager.shared.requestProducts(identifiers: identifiers, completion: completion)
            }
        } else {
            // 使用 StoreKit 1
            DYMIAPManager.shared.requestProducts(identifiers: identifiers, completion: completion)
        }
    }
    
    // MARK: - Purchase
    public func buy(productId: String, completion: PurchaseCompletion? = nil) {
        if shouldUseStoreKit2 {
            // 使用 StoreKit 2
            if #available(iOS 15.0, macOS 12.0, watchOS 8.0, tvOS 15.0, *) {
                if let completion = completion {
                    // productQuantity 已经通过 didSet 自动同步到 V2
                    DYMIAPManagerV2.shared.buy(productId: productId) { result, product, error in
                        if let error = error {
                            // 处理错误 - 确保在主线程执行
                            let dymError = self.convertToDYMError(error)
                            self.dispatchPurchaseCompletion(.failure(dymError), response: nil, completion: completion)
                        } else if let result = result {
                            // 将 StoreKit 2 的购买结果转换为 V1 兼容的结果
                            if let product = product {
                                self.handleStoreKit2PurchaseResult(result, product: product, completion: completion)
                            } else {
                                // 如果没有 Product 信息，使用默认处理
                                self.handleStoreKit2PurchaseResult(result, completion: completion)
                            }
                        } else {
                            let dymError = DYMError(code: .unknown, message: "Unknown purchase result")
                            self.dispatchPurchaseCompletion(.failure(dymError), response: nil, completion: completion)
                        }
                    }
                }
            } else {
                DYMIAPManager.shared.buy(productId: productId, completion: completion)
            }
        } else {
            // 使用 StoreKit 1
            DYMIAPManager.shared.buy(productId: productId, completion: completion)
        }
    }
    
    public func buy(product: SKProduct?, completion: PurchaseCompletion? = nil) {
        if shouldUseStoreKit2 {
            // 使用 StoreKit 2 - 需要将 SKProduct 转换为 Product
            if #available(iOS 15.0, macOS 12.0, watchOS 8.0, tvOS 15.0, *) {
                guard let completion = completion else { return }
                guard let skProduct = product else {
                    dispatchPurchaseCompletion(.failure(.noProducts), response: nil, completion: completion)
                    return
                }
                
                // 通过产品 ID 获取 StoreKit 2 的 Product
                Task {
                    do {
                        let products = try await Product.products(for: [skProduct.productIdentifier])
                        if let storeKit2Product = products.first {
                            DYMIAPManagerV2.shared.buy(product: storeKit2Product) { result, product, error in
                                if let error = error {
                                    // 处理错误 - 确保在主线程执行
                                    let dymError = self.convertToDYMError(error)
                                    self.dispatchPurchaseCompletion(.failure(dymError), response: nil, completion: completion)
                                } else if let result = result {
                                    // 将 StoreKit 2 的购买结果转换为 V1 兼容的结果
                                    if let product = product {
                                        self.handleStoreKit2PurchaseResult(result, product: product, completion: completion)
                                    } else {
                                        // 如果没有 Product 信息，使用默认处理
                                        self.handleStoreKit2PurchaseResult(result, completion: completion)
                                    }
                                } else {
                                    let dymError = DYMError(code: .unknown, message: "Unknown purchase result")
                                    self.dispatchPurchaseCompletion(.failure(dymError), response: nil, completion: completion)
                                }
                            }
                        } else {
                            self.dispatchPurchaseCompletion(.failure(.noProducts), response: nil, completion: completion)
                        }
                    } catch {
                        let dymError = self.convertToDYMError(error)
                        self.dispatchPurchaseCompletion(.failure(dymError), response: nil, completion: completion)
                    }
                }
            } else {
                DYMIAPManager.shared.buy(product: product, completion: completion)
            }
        } else {
            // 使用 StoreKit 1
            DYMIAPManager.shared.buy(product: product, completion: completion)
        }
    }
    
    // MARK: - Restore
    public func restrePurchase(completion: RestoreCompletion? = nil) {
        if shouldUseStoreKit2 {
            // 使用 StoreKit 2
            if #available(iOS 15.0, macOS 12.0, watchOS 8.0, tvOS 15.0, *) {
                if let completion = completion {
                    DYMIAPManagerV2.shared.restorePurchases { hasValidTransactions, verificationErrors in
                        // 将 StoreKit 2 的恢复结果转换为 V1 兼容的结果
                        self.handleStoreKit2RestoreResult(hasValidTransactions: hasValidTransactions, verificationErrors: verificationErrors, completion: completion)
                    }
                }
            } else {
                DYMIAPManager.shared.restrePurchase(completion: completion)
            }
        } else {
            // 使用 StoreKit 1
            DYMIAPManager.shared.restrePurchase(completion: completion)
        }
    }
    
    // MARK: - Product Quantity
    
    /// 购买数量（与 V1 保持一致）
    public var productQuantity: Int = 1 {
        didSet {
            // 同步设置到 V1 和 V2
            DYMIAPManager.shared.productQuantity = productQuantity
            if #available(iOS 15.0, macOS 12.0, watchOS 8.0, tvOS 15.0, *) {
                DYMIAPManagerV2.shared.productQuantity = productQuantity
            }
        }
    }
    
  
    
    // MARK: - Code Redemption
    public func presentCodeRedemptionSheet() {
        if shouldUseStoreKit2 {
            // 使用 StoreKit 2
            if #available(iOS 15.0, macOS 12.0, watchOS 8.0, tvOS 15.0, *) {
                DYMIAPManagerV2.shared.presentCodeRedemptionSheet()
            } else {
                DYMIAPManager.shared.presentCodeRedemptionSheet()
            }
        } else {
            // 使用 StoreKit 1
            DYMIAPManager.shared.presentCodeRedemptionSheet()
        }
    }
    
    // MARK: - Error Conversion
    
    /// 将任意错误转换为 DYMError
    /// - Parameter error: 原始错误
    /// - Returns: DYMError
    private func convertToDYMError(_ error: Error) -> DYMError {
        // 如果已经是 DYMError，直接返回
        if let dymError = error as? DYMError {
            return dymError
        }
        
        // 根据错误类型进行智能转换
        if let nsError = error as NSError? {
            // 根据错误域和代码进行转换
            switch nsError.domain {
            case "DYMIAPManagerV2":
                // V2 的错误，使用 V1 的错误代码
                return DYMError(code: .failed, message: nsError.localizedDescription)
            case "SKErrorDomain":
                // StoreKit 错误，使用 DYMError 的构造函数自动映射
                return DYMError(error)
            default:
                // 其他错误，使用通用失败代码
                return DYMError(code: .failed, message: nsError.localizedDescription)
            }
        }
        
        // 默认转换
        return DYMError(code: .failed, message: error.localizedDescription)
    }
    // MARK: - Main Thread Dispatch Helpers

    private func dispatchOnMain(_ work: @escaping () -> Void) {
        DispatchQueue.main.async(execute: work)
    }

    private func dispatchPurchaseCompletion(
        _ result: DYMPurchaseResult,
        response: [String: Any]?,
        completion: @escaping PurchaseCompletion
    ) {
        dispatchOnMain {
            completion(result, response)
        }
    }

    private func dispatchRestoreCompletion(
        receipt: String?,
        response: [String: Any]?,
        error: DYMError?,
        completion: @escaping RestoreCompletion
    ) {
        dispatchOnMain {
            completion(receipt, response, error)
        }
    }
    

}

// MARK: - StoreKit 2 Data Conversion Extensions
@available(iOS 15.0, macOS 12.0, watchOS 8.0, tvOS 15.0, *)
extension DYMIAPFacadeManager {
    
    // MARK: - Mock Classes for V1 Compatibility
    /// Mock SKProduct for V1 compatibility
    private class MockSKProduct: SKProduct, @unchecked Sendable {
        private let _productIdentifier: String
        private let _price: NSDecimalNumber
        private let _priceLocale: Locale
        private let _localizedTitle: String
        private let _localizedDescription: String
        
        init(productIdentifier: String, price: String, priceLocale: Locale, localizedTitle: String, localizedDescription: String) {
            self._productIdentifier = productIdentifier
            self._price = NSDecimalNumber(string: price)
            self._priceLocale = priceLocale
            self._localizedTitle = localizedTitle
            self._localizedDescription = localizedDescription
            super.init()
        }
        
        override public var productIdentifier: String { _productIdentifier }
        override public var price: NSDecimalNumber { _price }
        override public var priceLocale: Locale { _priceLocale }
        override public var localizedTitle: String { _localizedTitle }
        override public var localizedDescription: String { _localizedDescription }
    }
    
    /// Mock SKPaymentTransaction for V1 compatibility
    private class MockSKPaymentTransaction: SKPaymentTransaction, @unchecked Sendable {
        private let _transactionIdentifier: String?
        private let _transactionDate: Date?
        private let _transactionState: SKPaymentTransactionState
        
        init(transactionIdentifier: String?, transactionDate: Date?, transactionState: SKPaymentTransactionState) {
            self._transactionIdentifier = transactionIdentifier
            self._transactionDate = transactionDate
            self._transactionState = transactionState
            super.init()
        }
        
        override public var transactionIdentifier: String? { _transactionIdentifier }
        override public var transactionDate: Date? { _transactionDate }
        override public var transactionState: SKPaymentTransactionState { _transactionState }
    }
    
    // MARK: - Data Conversion Methods
    
    /// 将 StoreKit 2 Product 转换为 DYMProductModel
    /// - Parameter product: StoreKit 2 Product
    /// - Returns: DYMProductModel
    private func convertToDYMProductModel(from product: Product) -> DYMProductModel {
        let dymProduct = DYMProductModel(productId: product.id)
        
        // 创建 Mock SKProduct 用于兼容 V1 接口
        let mockSKProduct = MockSKProduct(
            productIdentifier: product.id,
            price: product.price.description,
            priceLocale: product.priceFormatStyle.locale,
            localizedTitle: product.displayName,
            localizedDescription: product.description
        )
        dymProduct.skproduct = mockSKProduct
        
        return dymProduct
    }
    
    /// 将 StoreKit 2 Transaction 转换为 DYMPurchaseDetail
    /// - Parameters:
    ///   - transaction: StoreKit 2 Transaction
    ///   - product: StoreKit 2 Product 对象
    ///   - receipt: String
    /// - Returns: DYMPurchaseDetail
    private func convertToDYMPurchaseDetail(from transaction: Transaction, product: Product, receipt: String) -> DYMPurchaseDetail {
        // 创建 Mock SKProduct 用于兼容 V1 接口，使用 Product 的完整信息
        let mockProduct = MockSKProduct(
            productIdentifier: transaction.productID,
            price: product.price.description,
            priceLocale: product.priceFormatStyle.locale,
            localizedTitle: product.displayName,
            localizedDescription: product.description
        )
        
        // 创建 Mock SKPaymentTransaction 用于兼容 V1 接口
        let mockTransaction = MockSKPaymentTransaction(
            transactionIdentifier: transaction.id.description,
            transactionDate: transaction.purchaseDate,
            transactionState: .purchased
        )
        
        return DYMPurchaseDetail(
            productId: transaction.productID,
            quantity: self.productQuantity,
            product: mockProduct,
            receipt: receipt,
            transaction: mockTransaction
        )
    }
    
    /// 将 StoreKit 2 Transaction 转换为 DYMPurchaseDetail（无 Product 信息时的重载）
    /// - Parameters:
    ///   - transaction: StoreKit 2 Transaction
    ///   - receipt: String
    /// - Returns: DYMPurchaseDetail
    private func convertToDYMPurchaseDetail(from transaction: Transaction, receipt: String) -> DYMPurchaseDetail {
        // 创建 Mock SKProduct 用于兼容 V1 接口，使用默认值
        let mockProduct = MockSKProduct(
            productIdentifier: transaction.productID,
            price: transaction.price?.description ?? "0.00",
            priceLocale: Locale(identifier: "en_US"),
            localizedTitle: transaction.productID,
            localizedDescription: transaction.productID
        )
        
        // 创建 Mock SKPaymentTransaction 用于兼容 V1 接口
        let mockTransaction = MockSKPaymentTransaction(
            transactionIdentifier: transaction.id.description,
            transactionDate: transaction.purchaseDate,
            transactionState: .purchased
        )
        
        return DYMPurchaseDetail(
            productId: transaction.productID,
            quantity: 1, // StoreKit 2 默认数量为 1
            product: mockProduct,
            receipt: receipt,
            transaction: mockTransaction
        )
    }

    private struct StoreKit2ProductSnapshot: Sendable {
        let price: String
        let priceLocale: Locale
        let displayName: String
        let description: String
        let quantity: Int
    }

    private struct ReceiptValidationOutcome: @unchecked Sendable {
        let response: [String: Any]?
        let error: Error?
    }

    private final class ReceiptRefreshHelper: NSObject, SKRequestDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Bool, Never>?
        private var request: SKReceiptRefreshRequest?
        private var selfRetain: ReceiptRefreshHelper?

        static func refresh() async -> Bool {
            let helper = ReceiptRefreshHelper()
            return await helper.start()
        }

        private func start() async -> Bool {
            await withCheckedContinuation { continuation in
                lock.lock()
                self.continuation = continuation
                self.selfRetain = self
                lock.unlock()

                DispatchQueue.main.async {
                    let refreshRequest = SKReceiptRefreshRequest()
                    refreshRequest.delegate = self

                    self.lock.lock()
                    guard self.continuation != nil else {
                        self.lock.unlock()
                        return
                    }
                    self.request = refreshRequest
                    self.lock.unlock()

                    refreshRequest.start()
                }
            }
        }

        private func finish(success: Bool) {
            lock.lock()
            let continuation = self.continuation
            self.continuation = nil
            self.request?.delegate = nil
            self.request = nil
            let retainedSelf = self.selfRetain
            self.selfRetain = nil
            lock.unlock()

            _ = retainedSelf
            continuation?.resume(returning: success)
        }

        func requestDidFinish(_ request: SKRequest) {
            DYMLogManager.logMessage("DYMIAPFacadeManager: SKReceiptRefreshRequest finished successfully")
            finish(success: true)
        }

        func request(_ request: SKRequest, didFailWithError error: Error) {
            DYMLogManager.logError("DYMIAPFacadeManager: SKReceiptRefreshRequest failed - \(error.localizedDescription)")
            finish(success: false)
        }
    }

    private func createPurchaseDetail(
        from transaction: Transaction,
        product: SKProduct,
        quantity: Int,
        receipt: String
    ) -> DYMPurchaseDetail {
        let mockTransaction = MockSKPaymentTransaction(
            transactionIdentifier: transaction.id.description,
            transactionDate: transaction.purchaseDate,
            transactionState: .purchased
        )

        return DYMPurchaseDetail(
            productId: transaction.productID,
            quantity: quantity,
            product: product,
            receipt: receipt,
            transaction: mockTransaction
        )
    }

    private func validateFirstReceipt(_ receipt: String, for product: SKProduct) async -> ReceiptValidationOutcome {
        await withCheckedContinuation { continuation in
            firstReceiptValidator(receipt, product) { response, error in
                continuation.resume(returning: ReceiptValidationOutcome(response: response, error: error))
            }
        }
    }

    private func validateRecoverReceipt(_ receipt: String) async -> ReceiptValidationOutcome {
        await withCheckedContinuation { continuation in
            recoverReceiptValidator(receipt) { response, error in
                continuation.resume(returning: ReceiptValidationOutcome(response: response, error: error))
            }
        }
    }
    
    /// 验证交易
    /// - Parameter result: 验证结果
    /// - Returns: 验证后的交易
    /// - Throws: 验证失败时抛出错误
    private func checkVerified<T>(_ result: VerificationResult<T>) throws -> T {
        switch result {
        case .unverified:
            throw DYMError(code: 401, message: "Transaction verification failed")
        case .verified(let safe):
            return safe
        }
    }
    
    /// 处理 StoreKit 2 购买结果（无 Product 信息时的重载）
    /// - Parameters:
    ///   - result: StoreKit 2 购买结果
    ///   - completion: V1 兼容的回调
    func handleStoreKit2PurchaseResult(_ result: Product.PurchaseResult, completion: @escaping PurchaseCompletion) {
        handleStoreKit2PurchaseResult(result, productInfo: nil, completion: completion)
    }
    
    /// 处理 StoreKit 2 购买结果（带 Product 信息）
    /// - Parameters:
    ///   - result: StoreKit 2 购买结果
    ///   - product: StoreKit 2 Product 对象
    ///   - completion: V1 兼容的回调
    func handleStoreKit2PurchaseResult(_ result: Product.PurchaseResult, product: Product, completion: @escaping PurchaseCompletion) {
        let snapshot = StoreKit2ProductSnapshot(
            price: product.price.description,
            priceLocale: product.priceFormatStyle.locale,
            displayName: product.displayName,
            description: product.description,
            quantity: self.productQuantity
        )
        handleStoreKit2PurchaseResult(result, productInfo: snapshot, completion: completion)
    }

    private func handleStoreKit2PurchaseResult(
        _ result: Product.PurchaseResult,
        productInfo: StoreKit2ProductSnapshot?,
        completion: @escaping PurchaseCompletion
    ) {
        switch result {
        case .success(let verification):
            Task {
                do {
                    let transaction = try self.checkVerified(verification)

                    // 获取收据（缺失时自动尝试 SKReceiptRefreshRequest 刷新）
                    let receiptResult = await self.getReceiptWithRefreshStatus()
                    guard var receipt = receiptResult.receipt else {
                        let error = DYMError(code: 103, dymCode: .noReceipt, message: "Failed to get receipt")
                        self.dispatchPurchaseCompletion(.failure(error), response: nil, completion: completion)
                        return
                    }

                    let resolvedInfo = productInfo ?? StoreKit2ProductSnapshot(
                        price: transaction.price?.description ?? "0.00",
                        priceLocale: Locale(identifier: "en_US"),
                        displayName: transaction.productID,
                        description: transaction.productID,
                        quantity: 1
                    )
                    let mockProduct = MockSKProduct(
                        productIdentifier: transaction.productID,
                        price: resolvedInfo.price,
                        priceLocale: resolvedInfo.priceLocale,
                        localizedTitle: resolvedInfo.displayName,
                        localizedDescription: resolvedInfo.description
                    )

                    var outcome = await self.validateFirstReceipt(receipt, for: mockProduct)

                    // 若读取的是尚未包含本次交易的旧收据且服务端验单失败，尝试刷新一次收据后重试
                    if let err = outcome.error,
                       !receiptResult.didRefresh,
                       let dymErr = err as? DYMError,
                       dymErr.dymCode == .failed,
                       let updatedReceipt = await self.refreshAndReadReceipt(),
                       updatedReceipt != receipt {
                        receipt = updatedReceipt
                        outcome = await self.validateFirstReceipt(receipt, for: mockProduct)
                    }

                    if let err = outcome.error {
                        let dymError = (err as? DYMError) ?? DYMError(err)
                        self.dispatchPurchaseCompletion(.failure(dymError), response: nil, completion: completion)
                    } else {
                        await transaction.finish()
                        let purchaseDetail = self.createPurchaseDetail(
                            from: transaction,
                            product: mockProduct,
                            quantity: resolvedInfo.quantity,
                            receipt: receipt
                        )
                        self.dispatchPurchaseCompletion(.succeed(purchaseDetail), response: outcome.response, completion: completion)
                    }
                } catch {
                    let dymError = (error as? DYMError) ?? DYMError(code: 401, message: "Transaction verification failed")
                    self.dispatchPurchaseCompletion(.failure(dymError), response: nil, completion: completion)
                }
            }
            
        case .pending:
            let error = DYMError(code: .paymentCancelled, message: "Purchase is pending")
            dispatchPurchaseCompletion(.failure(error), response: nil, completion: completion)
            
        case .userCancelled:
            let error = DYMError(code: .paymentCancelled, message: "User cancelled the purchase")
            dispatchPurchaseCompletion(.failure(error), response: nil, completion: completion)
            
        @unknown default:
            let error = DYMError(code: .unknown, message: "Unknown error occurred")
            dispatchPurchaseCompletion(.failure(error), response: nil, completion: completion)
        }
    }
    
    /// 处理 StoreKit 2 恢复结果
    /// - Parameters:
    ///   - hasValidTransactions: 是否有有效交易
    ///   - verificationErrors: 验证错误
    ///   - completion: V1 兼容的回调
    func handleStoreKit2RestoreResult(hasValidTransactions: Bool, verificationErrors: [Error], completion: @escaping RestoreCompletion) {
        if !verificationErrors.isEmpty {
            let error = DYMError(code: .failed, message: "Transaction verification failed")
            dispatchRestoreCompletion(receipt: nil, response: nil, error: error, completion: completion)
            return
        }
        
        if !hasValidTransactions {
            dispatchRestoreCompletion(receipt: nil, response: nil, error: .noPurchased, completion: completion)
            return
        }
        
        // 获取收据并验证
        Task {
            let receiptResult = await self.getReceiptWithRefreshStatus()
            guard var receipt = receiptResult.receipt else {
                let error = DYMError(code: 103, dymCode: .noReceipt, message: "Failed to get receipt")
                self.dispatchRestoreCompletion(receipt: nil, response: nil, error: error, completion: completion)
                return
            }

            var outcome = await self.validateRecoverReceipt(receipt)

            // 若读取的是旧收据且服务端恢复验单失败，尝试刷新一次收据后重试
            if let err = outcome.error,
               !receiptResult.didRefresh,
               let dymErr = err as? DYMError,
               dymErr.dymCode == .failed,
               let updatedReceipt = await self.refreshAndReadReceipt(),
               updatedReceipt != receipt {
                receipt = updatedReceipt
                outcome = await self.validateRecoverReceipt(receipt)
            }

            if let err = outcome.error {
                let dymError = (err as? DYMError) ?? DYMError(err)
                self.dispatchRestoreCompletion(receipt: nil, response: nil, error: dymError, completion: completion)
            } else {
                self.dispatchRestoreCompletion(receipt: receipt, response: outcome.response, error: nil, completion: completion)
            }
        }
    }
    
    /// 获取收据（文件缺失或为空时，先尝试 SKReceiptRefreshRequest 刷新）
    /// - Returns: 收据字符串
    func getReceipt() async -> String? {
        return await getReceiptWithRefreshStatus().receipt
    }

    private func getReceiptWithRefreshStatus() async -> (receipt: String?, didRefresh: Bool) {
        if let receipt = readReceiptFromDisk() {
            return (receipt, false)
        }

        DYMLogManager.logMessage("DYMIAPFacadeManager: App Store receipt missing or empty, attempting SKReceiptRefreshRequest")
        let refreshedReceipt = await refreshAndReadReceipt()
        return (refreshedReceipt, true)
    }

    private func refreshAndReadReceipt() async -> String? {
        _ = await receiptRefresher()
        return readReceiptFromDisk()
    }

    private func readReceiptFromDisk() -> String? {
        guard let appStoreReceiptURL = receiptURLProvider() else {
            return nil
        }

        guard FileManager.default.fileExists(atPath: appStoreReceiptURL.path) else {
            return nil
        }

        let receiptData: Data
        do {
            receiptData = try Data(contentsOf: appStoreReceiptURL, options: .alwaysMapped)
        } catch {
            DYMLogManager.logError("DYMIAPFacadeManager: Couldn't read receipt data - \(error.localizedDescription)")
            return nil
        }

        guard !receiptData.isEmpty else {
            DYMLogManager.logMessage("DYMIAPFacadeManager: Receipt file is empty")
            return nil
        }

        return receiptData.base64EncodedString()
    }
}

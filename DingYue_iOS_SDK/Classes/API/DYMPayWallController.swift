//
//  DYMPayWallController.swift
//  DingYueMobileSDK
//
//  Created by 靖核 on 2022/4/3.
//

import UIKit
import WebKit
import StoreKit

@objc public protocol DYMPayWallActionDelegate: NSObjectProtocol {
    @objc optional func payWallDidAppear(baseViewController:UIViewController)//内购页显示
    @objc optional func payWallDidDisappear(baseViewController:UIViewController)//内购页消失
    @objc optional func clickTermsAction(baseViewController:UIViewController)//使用协议
    @objc optional func clickPrivacyAction(baseViewController:UIViewController)//隐私政策
    @objc optional func clickCloseButton(baseViewController:UIViewController)//关闭按钮事件
    @objc optional func clickPurchaseButton(baseViewController:UIViewController)//购买
    @objc optional func clickRestoreButton(baseViewController:UIViewController)//恢复
}

public class DYMPayWallController: UIViewController, UIGestureRecognizerDelegate {
    var custemedProducts:[Subscription] = []
    var tempCachedProducts:[Dictionary<String,Any>] = []
    var paywalls:[SKProduct] = []
    var completion:DYMPurchaseCompletion?
    public weak var delegate: DYMPayWallActionDelegate?
    var loadingTimer:Timer?
    var currentPaywallId:String?
    var extras:[String:Any]?
    
    // MARK: - 手势识别器与交互式转场
    var interactiveTransitionDelegate: DYMPaywallInteractiveTransitionDelegate?
    private var panGestureRecognizer: UIPanGestureRecognizer?
    private var edgePanGestureRecognizer: UIScreenEdgePanGestureRecognizer?
    private var initialTouchPoint: CGPoint = .zero
    private var isInteractiveDismissInProgress: Bool = false
    private var activeInteractiveDirection: DYMPaywallInteractiveDismissDirection?
    private var interactiveStartTranslation: CGPoint = .zero
    private var shouldIgnoreCurrentPanGesture: Bool = false

    
    lazy var activity:UIActivityIndicatorView = {
        let activity = UIActivityIndicatorView(style: .large)
        activity.backgroundColor = .white
        activity.color = .gray
        activity.startAnimating()
        activity.translatesAutoresizingMaskIntoConstraints = false
        return activity
    }()
    private let scriptMessageHandlerNames = [
        "vip_close",
        "vip_restore",
        "vip_terms",
        "vip_privacy",
        "vip_purchase",
        "vip_choose"
    ]
    private lazy var webCustomConfiguration: WKWebViewConfiguration = {
        let preference = WKPreferences()
        let config = WKWebViewConfiguration()
        config.preferences = preference
        config.userContentController = WKUserContentController()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.preferences.setValue(true, forKey: "allowFileAccessFromFileURLs")
        config.setValue(true, forKey: "allowUniversalAccessFromFileURLs")
        return config
    }()
    private lazy var webView: WKWebView = {
        let webView = WKWebView(frame: .zero, configuration: self.webCustomConfiguration)
        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.scrollView.showsHorizontalScrollIndicator = false
        webView.scrollView.showsVerticalScrollIndicator = false
        webView.navigationDelegate = self
        webView.scrollView.bounces = false
        if #available(iOS 11.0, *) { webView.scrollView.contentInsetAdjustmentBehavior = .never }
        return webView
    }()
  
    private lazy var eventManager: DYMEventManager = {
        return DYMEventManager.shared
    }()

    public override func viewDidLoad() {
        super.viewDidLoad()
        // Do any additional setup after loading the view.
        self.view.backgroundColor = .white
        view.addSubview(webView)
        // 跟随当前容器尺寸变化，支持折叠、展开和旋转。
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.topAnchor.constraint(equalTo: view.topAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        view.addSubview(activity)
        setUpUI()
        // 设置展示样式和手势
        setupPresentationStyle()
        setupGestureRecognizers()

        if DYMDefaultsManager.shared.isLoadingStatus == true {
            activity.isHidden = true
            loadWebView()
        } else {
            activity.isHidden = false
            loadingTimer = Timer.scheduledTimer(timeInterval: 1, target: self, selector: #selector(changeLoadingStatus), userInfo: nil, repeats: true)
        }
    }
    func setUpUI() {
        // 设置 activity 居中约束
        NSLayoutConstraint.activate([
            activity.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            activity.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
    }

    @objc func changeLoadingStatus() {
        if DYMDefaultsManager.shared.isLoadingStatus == true {
            activity.isHidden = true
            loadWebView()
            stopLoadingTimer()
        }
    }

    func stopLoadingTimer() {
        if loadingTimer != nil {
            loadingTimer?.invalidate()
            loadingTimer = nil
        }
    }
    
    // MARK: - 展示样式和手势设置
    private func setupPresentationStyle() {
        let presentationStyle = DYMConfiguration.shared.paywallConfig.presentationStyle
        
        // modalPresentationStyle 现在在 DYMobileSDK.showVisualPaywall 中统一设置
        // 这里只处理 iOS 15+ 的 sheetPresentationController 配置
        if presentationStyle == .bottomSheet {
            if #available(iOS 15.0, *) {
                sheetPresentationController?.detents = [.large()]
                sheetPresentationController?.prefersGrabberVisible = true
            }
        }
    }
    
    private func setupGestureRecognizers() {
        // 下滑手势关闭
        if DYMConfiguration.shared.paywallConfig.enableSwipeToDismiss {
            panGestureRecognizer = UIPanGestureRecognizer(target: self, action: #selector(handlePanGesture))
            panGestureRecognizer?.delegate = self
            view.addGestureRecognizer(panGestureRecognizer!)
        }
        
        // 侧滑手势关闭
        if DYMConfiguration.shared.paywallConfig.enableSwipeToDismissFromEdge {
            edgePanGestureRecognizer = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handleEdgePanGesture))
            edgePanGestureRecognizer?.edges = .left
            edgePanGestureRecognizer?.delegate = self
            view.addGestureRecognizer(edgePanGestureRecognizer!)
        }
    }

    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        self.registerScriptMessageHandlers()
    }
    public override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        self.currentPaywallId = DYMDefaultsManager.shared.cachedPaywallPageIdentifier
        self.trackWithPayWallInfo(eventName: "ENTER_PAYWALL")
        self.delegate?.payWallDidAppear?(baseViewController: self)
    }

    public override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        self.trackWithPayWallInfo(eventName: "EXIT_PAYWALL")
        stopLoadingTimer()
        removeScriptMessageHandlers()
        if self.isBeingDismissed || self.isMovingFromParent {
            // 仅在页面真正关闭时清理转场代理与手势，避免弹出隐私协议/条款页返回后手势失效
            self.transitioningDelegate = nil
            self.interactiveTransitionDelegate = nil
            cleanupGestureRecognizers()
        }
        self.delegate?.payWallDidDisappear?(baseViewController: self)
    }
    
    public func loadWebView() {

       
        if DYMDefaultsManager.shared.isUseNativePaywall {
            if let nativePaywallFullPath = DYMDefaultsManager.shared.nativePaywallPath, let basePath = DYMDefaultsManager.shared.nativePaywallBasePath {
                let url = URL(fileURLWithPath: nativePaywallFullPath)
                webView.loadFileURL(url, allowingReadAccessTo: URL(fileURLWithPath: basePath))
            } else {
                let sdkBundle = Bundle(for: DYMobileSDK.self)
                guard let resourceBundleURL = sdkBundle.url(forResource: "DingYue_iOS_SDK", withExtension: "bundle")else { fatalError("DingYue_iOS_SDK.bundle not found, do not display SDK default paywall!") }
                guard let resourceBundle = Bundle(url: resourceBundleURL)else { fatalError("Cannot access DingYue_iOS_SDK.bundle,do not display SDK default paywall!") }
                let path = resourceBundle.path(forResource: "index", ofType: "html")
                let htmlUrl = URL(fileURLWithPath: path!)
                webView.loadFileURL(htmlUrl, allowingReadAccessTo: htmlUrl)
            }
        } else {
            if DYMDefaultsManager.shared.cachedPaywalls != nil && DYMDefaultsManager.shared.cachedPaywallPageIdentifier != nil {
                let basePath = UserProperties.pallwallPath ?? ""
                let fullPath = basePath + "/index.html"
                let url = URL(fileURLWithPath: fullPath)
                webView.loadFileURL(url, allowingReadAccessTo: URL(fileURLWithPath: basePath))
            } else {
                
                if let defaultPaywallPath = DYMDefaultsManager.shared.defaultPaywallPath {
                    let url = URL(fileURLWithPath: defaultPaywallPath)
                    webView.loadFileURL(url, allowingReadAccessTo: url)
                } else {
                    let sdkBundle = Bundle(for: DYMobileSDK.self)
                    guard let resourceBundleURL = sdkBundle.url(forResource: "DingYue_iOS_SDK", withExtension: "bundle")else { fatalError("DingYue_iOS_SDK.bundle not found, do not display SDK default paywall!") }
                    guard let resourceBundle = Bundle(url: resourceBundleURL)else { fatalError("Cannot access DingYue_iOS_SDK.bundle,do not display SDK default paywall!") }
                    let path = resourceBundle.path(forResource: "index", ofType: "html")
                    let htmlUrl = URL(fileURLWithPath: path!)
                    webView.loadFileURL(htmlUrl, allowingReadAccessTo: htmlUrl)
                }
            }
        }
    }
    ///刷新页面
    public func refreshView() {
        webView.reload()
    }
    private func registerScriptMessageHandlers() {
        removeScriptMessageHandlers() //先移除旧的脚本消息处理器
        for name in scriptMessageHandlerNames {
            self.webCustomConfiguration.userContentController.add(self, name: name)
        }
    }

    private func removeScriptMessageHandlers() {
        for name in scriptMessageHandlerNames {
            self.webCustomConfiguration.userContentController.removeScriptMessageHandler(forName: name)
        }
    }
    
    private func cleanupGestureRecognizers() {
        if let panGesture = panGestureRecognizer {
            view.removeGestureRecognizer(panGesture)
            panGestureRecognizer = nil
        }
        
        if let edgePanGesture = edgePanGestureRecognizer {
            view.removeGestureRecognizer(edgePanGesture)
            edgePanGestureRecognizer = nil
        }
    }
    deinit {
        DYMLogManager.debugLog("DYMPayWallController deinit")
    }
    // MARK: - 交互式转场辅助方法
    private var supportsInteractiveDismiss: Bool {
        guard let transitionDelegate = interactiveTransitionDelegate,
              transitioningDelegate === transitionDelegate,
              presentingViewController != nil,
              presentedViewController == nil else {
            return false
        }
        return true
    }

    private func clampedInteractiveProgress(_ rawProgress: CGFloat) -> CGFloat {
        return min(max(rawProgress, 0.001), 0.999)
    }

    @discardableResult
    private func startInteractiveDismissIfPossible(direction: DYMPaywallInteractiveDismissDirection,
                                                   startTranslation: CGPoint,
                                                   initialProgress: CGFloat) -> Bool {
        guard !isInteractiveDismissInProgress,
              transitionCoordinator == nil,
              supportsInteractiveDismiss,
              let transitionDelegate = interactiveTransitionDelegate else {
            return false
        }

        let interactionController = transitionDelegate.beginInteractiveDismiss(direction: direction)
        isInteractiveDismissInProgress = true
        activeInteractiveDirection = direction
        interactiveStartTranslation = startTranslation

        var didCompleteWithoutCancel = false
        var hasCleanedUp = false
        let cleanupInteractiveState = {
            guard !hasCleanedUp else { return }
            hasCleanedUp = true
            self.isInteractiveDismissInProgress = false
            self.activeInteractiveDirection = nil
            self.interactiveStartTranslation = .zero
            transitionDelegate.clearInteractiveDismiss()
        }

        dismiss(animated: true) {
            cleanupInteractiveState()
            let didDismiss = didCompleteWithoutCancel || (self.presentingViewController == nil)
            if didDismiss {
                self.delegate?.clickCloseButton?(baseViewController: self)
            }
        }

        guard let coordinator = transitionCoordinator else {
            cleanupInteractiveState()
            return false
        }

        coordinator.animate(alongsideTransition: nil) { context in
            didCompleteWithoutCancel = !context.isCancelled
            cleanupInteractiveState()
        }

        interactionController.update(clampedInteractiveProgress(initialProgress))
        return true
    }

    // MARK: - 手势处理方法
    @objc private func handlePanGesture(_ gesture: UIPanGestureRecognizer) {
        // 使用静止坐标系测量位移与速度，避免交互式转场移动 self.view.frame 时引起手势坐标反馈抖动
        let coordinateView = view.window ?? view.superview ?? view
        let translation = gesture.translation(in: coordinateView)
        let velocity = gesture.velocity(in: coordinateView)

        if supportsInteractiveDismiss || isInteractiveDismissInProgress {
            handleInteractivePanGesture(gesture, translation: translation, velocity: velocity)
            return
        }

        handleFallbackPanGesture(gesture, translation: translation, velocity: velocity)
    }

    private func handleInteractivePanGesture(_ gesture: UIPanGestureRecognizer,
                                             translation: CGPoint,
                                             velocity: CGPoint) {
        switch gesture.state {
        case .began:
            initialTouchPoint = gesture.location(in: view)
            shouldIgnoreCurrentPanGesture = false

        case .changed:
            if isInteractiveDismissInProgress {
                guard activeInteractiveDirection == .down,
                      let interactionController = interactiveTransitionDelegate?.interactionController else {
                    return
                }
                let effectiveY = max(0, translation.y - interactiveStartTranslation.y)
                let progress = effectiveY / max(view.bounds.height, 1.0)
                interactionController.update(clampedInteractiveProgress(progress))
                return
            }

            guard !shouldIgnoreCurrentPanGesture else { return }

            // 若手势明显以横向为主（如 H5 轮播滑动），本次手势不触发下拉关闭
            if abs(translation.x) > abs(translation.y) && abs(translation.x) > 8 {
                shouldIgnoreCurrentPanGesture = true
                return
            }

            // 仅在网页已滚动到顶部且明确向下拖动时启动交互式退场，避免与网页滚动冲突
            if translation.y > 0 && abs(translation.y) > abs(translation.x) && webView.scrollView.contentOffset.y <= 0.5 {
                startInteractiveDismissIfPossible(direction: .down,
                                                  startTranslation: translation,
                                                  initialProgress: 0.001)
            }

        case .ended:
            shouldIgnoreCurrentPanGesture = false
            guard isInteractiveDismissInProgress,
                  activeInteractiveDirection == .down,
                  let interactionController = interactiveTransitionDelegate?.interactionController else {
                return
            }
            let effectiveY = max(0, translation.y - interactiveStartTranslation.y)
            let progress = effectiveY / max(view.bounds.height, 1.0)
            let shouldDismiss = (progress > 0.3 && velocity.y >= -300) || velocity.y > 500
            if shouldDismiss {
                interactionController.finish()
            } else {
                interactionController.cancel()
            }

        case .cancelled, .failed:
            shouldIgnoreCurrentPanGesture = false
            guard isInteractiveDismissInProgress,
                  activeInteractiveDirection == .down,
                  let interactionController = interactiveTransitionDelegate?.interactionController else {
                return
            }
            interactionController.cancel()

        default:
            break
        }
    }

    private func handleFallbackPanGesture(_ gesture: UIPanGestureRecognizer,
                                          translation: CGPoint,
                                          velocity: CGPoint) {
        switch gesture.state {
        case .began:
            initialTouchPoint = gesture.location(in: view)

        case .changed:
            // 只允许向下滑动
            if translation.y > 0 {
                let progress = min(translation.y / max(view.bounds.height, 1.0), 1.0)
                view.transform = CGAffineTransform(translationX: 0, y: translation.y * 0.3)
                view.alpha = 1.0 - progress * 0.3
            }

        case .ended:
            let shouldDismiss = translation.y > view.bounds.height * 0.3 || velocity.y > 500

            if shouldDismiss {
                // 执行关闭动画
                UIView.animate(withDuration: 0.3, animations: { [weak self] in
                    self?.view.transform = CGAffineTransform(translationX: 0, y: self?.view.bounds.height ?? 0)
                    self?.view.alpha = 0
                }) { [weak self] _ in
                    guard let self = self else { return }
                    self.dismiss(animated: false) {
                        self.delegate?.clickCloseButton?(baseViewController: self)
                    }
                }
            } else {
                // 恢复原位置
                UIView.animate(withDuration: 0.3) { [weak self] in
                    self?.view.transform = .identity
                    self?.view.alpha = 1.0
                }
            }

        case .cancelled, .failed:
            UIView.animate(withDuration: 0.3) { [weak self] in
                self?.view.transform = .identity
                self?.view.alpha = 1.0
            }

        default:
            break
        }
    }

    @objc private func handleEdgePanGesture(_ gesture: UIScreenEdgePanGestureRecognizer) {
        let coordinateView = view.window ?? view.superview ?? view
        let translation = gesture.translation(in: coordinateView)
        let velocity = gesture.velocity(in: coordinateView)

        if supportsInteractiveDismiss || isInteractiveDismissInProgress {
            handleInteractiveEdgePanGesture(gesture, translation: translation, velocity: velocity)
            return
        }

        handleFallbackEdgePanGesture(gesture, translation: translation, velocity: velocity)
    }

    private func handleInteractiveEdgePanGesture(_ gesture: UIScreenEdgePanGestureRecognizer,
                                                 translation: CGPoint,
                                                 velocity: CGPoint) {
        switch gesture.state {
        case .began:
            initialTouchPoint = gesture.location(in: view)

        case .changed:
            if isInteractiveDismissInProgress {
                guard activeInteractiveDirection == .right,
                      let interactionController = interactiveTransitionDelegate?.interactionController else {
                    return
                }
                let effectiveX = max(0, translation.x - interactiveStartTranslation.x)
                let progress = effectiveX / max(view.bounds.width, 1.0)
                interactionController.update(clampedInteractiveProgress(progress))
                return
            }

            if translation.x > 0 {
                let initialProgress = translation.x / max(view.bounds.width, 1.0)
                startInteractiveDismissIfPossible(direction: .right,
                                                  startTranslation: .zero,
                                                  initialProgress: initialProgress)
            }

        case .ended:
            guard isInteractiveDismissInProgress,
                  activeInteractiveDirection == .right,
                  let interactionController = interactiveTransitionDelegate?.interactionController else {
                return
            }
            let effectiveX = max(0, translation.x - interactiveStartTranslation.x)
            let progress = effectiveX / max(view.bounds.width, 1.0)
            let shouldDismiss = (progress > 0.3 && velocity.x >= -300) || velocity.x > 500
            if shouldDismiss {
                interactionController.finish()
            } else {
                interactionController.cancel()
            }

        case .cancelled, .failed:
            guard isInteractiveDismissInProgress,
                  activeInteractiveDirection == .right,
                  let interactionController = interactiveTransitionDelegate?.interactionController else {
                return
            }
            interactionController.cancel()

        default:
            break
        }
    }

    private func handleFallbackEdgePanGesture(_ gesture: UIScreenEdgePanGestureRecognizer,
                                              translation: CGPoint,
                                              velocity: CGPoint) {
        switch gesture.state {
        case .began:
            initialTouchPoint = gesture.location(in: view)

        case .changed:
            // 只允许向右滑动
            if translation.x > 0 {
                let progress = min(translation.x / max(view.bounds.width, 1.0), 1.0)
                view.transform = CGAffineTransform(translationX: translation.x * 0.3, y: 0)
                view.alpha = 1.0 - progress * 0.3
            }

        case .ended:
            let shouldDismiss = translation.x > view.bounds.width * 0.3 || velocity.x > 500

            if shouldDismiss {
                // 执行关闭动画
                UIView.animate(withDuration: 0.3, animations: { [weak self] in
                    self?.view.transform = CGAffineTransform(translationX: self?.view.bounds.width ?? 0, y: 0)
                    self?.view.alpha = 0
                }) { [weak self] _ in
                    guard let self = self else { return }
                    self.dismiss(animated: false) {
                        self.delegate?.clickCloseButton?(baseViewController: self)
                    }
                }
            } else {
                // 恢复原位置
                UIView.animate(withDuration: 0.3) { [weak self] in
                    self?.view.transform = .identity
                    self?.view.alpha = 1.0
                }
            }

        case .cancelled, .failed:
            UIView.animate(withDuration: 0.3) { [weak self] in
                self?.view.transform = .identity
                self?.view.alpha = 1.0
            }

        default:
            break
        }
    }

    // MARK: - UIGestureRecognizerDelegate
    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // 避免左边缘侧滑与通用下滑手势同时触发
        if (gestureRecognizer == panGestureRecognizer && otherGestureRecognizer == edgePanGestureRecognizer) ||
           (gestureRecognizer == edgePanGestureRecognizer && otherGestureRecognizer == panGestureRecognizer) {
            return false
        }
        // 允许手势同时识别，避免与 WebView 滚动冲突
        return true
    }
    
    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // 左边缘侧滑优先于通用下滑手势
        if gestureRecognizer == edgePanGestureRecognizer && otherGestureRecognizer == panGestureRecognizer {
            return true
        }
        // 确保我们的手势优先级更高
        if gestureRecognizer == panGestureRecognizer || gestureRecognizer == edgePanGestureRecognizer {
            return false
        }
        return true
    }
}

extension DYMPayWallController: WKNavigationDelegate, WKScriptMessageHandler {
    
    public func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        //跳转到应用
        if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url{
            UIApplication.shared.open(url)
            decisionHandler(WKNavigationActionPolicy.cancel)
        } else {
            if navigationAction.targetFrame == nil {
                webView.load(navigationAction.request)
            }
            decisionHandler(WKNavigationActionPolicy.allow)
        }
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let videoPlayJS = """
              var videos = document.querySelectorAll('video');
              videos.forEach(function(video) {
                  video.play();
              });
              """
        webView.evaluateJavaScript(videoPlayJS) { [weak self] (result, error) in
            if let error = error {
                print("Error executing JavaScript: \(error)")
            } else {
                print("All videos should now play.")
            }
        }
        //系统语言
        let languageCode = NSLocale.preferredLanguages[0]
        //内购项信息
        var cachedProducts:[Subscription] = self.custemedProducts
        if let products = DYMDefaultsManager.shared.cachedProducts, !products.isEmpty{
            cachedProducts = products
        }
        
        var productsArray = [Dictionary<String,Any>]()
        for item in cachedProducts {
            var array:Dictionary<String, Any> = [
                "type":item.type,
                "name":item.name,
                "platformProductId":item.platformProductId,
                "period":item.period ?? "",
                "currency":item.currencyCode,
                "price": item.price.description.stringValue,
                "description":item.subscriptionDescription ?? ""
            ]
            if let groupId = item.appleSubscriptionGroupId {
                array["appleSubscriptionGroupId"] = groupId
            }
            productsArray.append(array)
        }
        self.tempCachedProducts = productsArray
        //传给内购页的数据字典
        var dic = [
            "system_language":languageCode,
            "products":productsArray
        ] as [String : Any]
        
        if let extra = extras {
            dic["extra"] = extra
        }
        
        let jsonString = getJSONStringFromDictionary(dictionary: dic as NSDictionary)
        let data = jsonString.data(using: .utf8)
        let base64Str:String? = data?.base64EncodedString() as? String
        webView.evaluateJavaScript("iostojs('\(base64Str!)')") { [weak self] (response, error) in
        }
    }
    
    public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == "vip_close" {
            self.trackWithPayWallInfo(eventName: "EXIT_PURCHASE")
            self.dismiss(animated: true) {
                self.delegate?.clickCloseButton?(baseViewController: self)
            }
        }else if message.name == "vip_restore" {

            ProgressView.show(rootViewConroller: self)
            DYMobileSDK.restorePurchase { [weak self] receipt, purchaseResult, purchasedProduct, error in
                Self.runOnMain {
                    ProgressView.stop()
                    guard let self = self else { return }
                    self.completion?(receipt, purchaseResult, purchasedProduct, error)
                    if error == nil {
                        self.trackWithPayWallInfo(eventName: "RESTORE_PURCHASE_SUCCESS")
                        self.dismiss(animated: true, completion: nil)
                    } else {
                        self.trackWithPayWallInfo(eventName: "RESTORE_PURCHASE_FAIL")
                    }
                }
            }
            
            self.delegate?.clickRestoreButton?(baseViewController: self)
        } else if message.name == "vip_terms" {
            eventManager.track(event: "ABOUT_TERMSOFSERVICE")
            if let delegate = self.delegate, delegate.responds(to: #selector(delegate.clickTermsAction(baseViewController:))) {
                   delegate.clickTermsAction?(baseViewController: self)
               }
        }else if message.name == "vip_privacy" {
            eventManager.track(event: "ABOUT_PRIVACYPOLICY")
            if let delegate = self.delegate, delegate.responds(to: #selector(delegate.clickPrivacyAction(baseViewController:))) {
                  delegate.clickPrivacyAction?(baseViewController: self)
              }
            
        }else if message.name == "vip_purchase" {

            let dic = message.body as? Dictionary<String,Any>
            if let productId = dic?["productId"] as? String {
                var productPrice:String?
                if self.tempCachedProducts.count > 0 {
                    for dic in self.tempCachedProducts {
                        if productId == dic["platformProductId"] as? String {
                            productPrice = dic["price"] as? String
                        }
                    }
                }
                self.buyWithProductId(productId, productPrice: productPrice)
            } else {
                self.completion?(nil,nil,nil,.noProductIds)
                self.eventManager.track(event: "PURCHASE_FAIL_DETAIL", extra: "no productId from h5")
            }
            
            self.delegate?.clickPurchaseButton?(baseViewController: self)
        }
    }

    func buyWithProductId(_ productId:String, productPrice:String? = nil) {
        ProgressView.show(rootViewConroller: self)
        UserProperties.userSubscriptionPurchasedSourcesType = .DYPaywall//以更新用户购买来源属性
        DYMobileSDK.purchase(productId: productId, productPrice: productPrice) { [weak self] receipt, purchaseResult, purchasedProduct, error in
            Self.runOnMain {
                ProgressView.stop()
                guard let self = self else { return }
                self.completion?(receipt, purchaseResult, purchasedProduct, error)
                if error == nil {
                    self.trackWithPayWallInfo(eventName: "PURCHASE_SUCCESS")

                    self.dismiss(animated: true, completion: nil)
                } else {
                    self.trackWithPayWallInfo(eventName: "PURCHASE_FAIL")
                    self.eventManager.track(event: "PURCHASE_FAIL_DETAIL", extra: error?.debugDescription)
                }
            }
        }
    }

    static func runOnMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    func trackWithPayWallInfo(eventName:String) {
        if let paywallId = self.currentPaywallId {
            let middleIndex = paywallId.firstIndex(of: "/")
            let id = String(paywallId[..<middleIndex!])
            let version = String(paywallId[paywallId.index(after: middleIndex!)...])

            self.eventManager.track(event: eventName, extra: version, user: id)
        } else {
            self.eventManager.track(event: eventName)
        }
    }

    // 字典转JSONString
    func getJSONStringFromDictionary(dictionary:NSDictionary) -> String {
        if (!JSONSerialization.isValidJSONObject(dictionary)) {
            return ""
        }
        let data : NSData! = try! JSONSerialization.data(withJSONObject: dictionary, options: []) as NSData?
        let JSONString = NSString(data:data as Data,encoding: String.Encoding.utf8.rawValue)
        return JSONString! as String
    }

}
 

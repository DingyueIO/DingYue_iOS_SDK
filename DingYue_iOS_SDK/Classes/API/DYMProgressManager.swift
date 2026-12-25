//
//  DYMProgressManager.swift
//  DingYueMobileSDK
//
//  Created by hua on 2022/6/24.
//

import UIKit

class ProgressView: NSObject {
    static let shared: ProgressView = ProgressView()
    lazy var progressView: UIView = {
        let baseView = UIView()
        baseView.translatesAutoresizingMaskIntoConstraints = false
        baseView.backgroundColor = .lightGray
        baseView.alpha = 0.3
        baseView.addSubview(activity)
        NSLayoutConstraint.activate([
            activity.centerXAnchor.constraint(equalTo: baseView.centerXAnchor),
            activity.centerYAnchor.constraint(equalTo: baseView.centerYAnchor)
        ])
        return baseView
    }()

    lazy var activity: UIActivityIndicatorView = {
        let activity = UIActivityIndicatorView(style: .large)
        activity.translatesAutoresizingMaskIntoConstraints = false
        activity.backgroundColor = .clear
        return activity
    }()

    private class func runOnMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    class func show(rootViewConroller: UIViewController) {
        runOnMain { [weak rootViewConroller] in
            guard let containerView = rootViewConroller?.view else { return }
            let overlay = shared.progressView
            overlay.removeFromSuperview()
            containerView.addSubview(overlay)
            // 跟随当前容器尺寸变化，支持折叠、展开、旋转及非全屏展示。
            NSLayoutConstraint.activate([
                overlay.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
                overlay.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
                overlay.topAnchor.constraint(equalTo: containerView.topAnchor),
                overlay.bottomAnchor.constraint(equalTo: containerView.bottomAnchor)
            ])
            shared.activity.startAnimating()
        }
    }

    class func stop() {
        runOnMain {
            shared.activity.stopAnimating()
            shared.progressView.removeFromSuperview()
        }
    }
}

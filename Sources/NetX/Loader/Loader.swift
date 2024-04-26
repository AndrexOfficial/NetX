//
//  Loader.swift
//  NetworkManagerAsyncAwait
//
//  Created by Mapelli, Andrea Maria on 28/09/22.
//

import Foundation
import UIKit
import Lottie

extension Loader {
    
    static func show(animated: Bool = true, loaderLottieConfig: (loaderName: String, backgroundDimming: Bool)?) {
        DispatchQueue.main.async {
            var keyWindow: UIWindow?
            if #available(iOS 13, *) {
                if #available(iOS 15, *) {
                    keyWindow = UIApplication.shared.connectedScenes
                    // Keep only active scenes, onscreen and visible to the user
                        .filter { $0.activationState == .foregroundActive }
                    // Keep only the first `UIWindowScene`
                        .first(where: { $0 is UIWindowScene })
                    // Get its associated windows
                        .flatMap({ $0 as? UIWindowScene })?.windows
                    // keep only the key window
                        .first(where: \.isKeyWindow)
                } else {
                    keyWindow = UIApplication.shared.windows.first(where: { $0.isKeyWindow })
                }
            } else {
                keyWindow = (UIApplication.shared.delegate?.window)!
            }
            
            guard let keyWindowSafe = keyWindow else {
                return
            }
            
            guard !Loader.shared.isPresenting else {
                keyWindowSafe.bringSubviewToFront(Loader.shared)
                return
            }
            
            let loader = Loader.shared
            loader.alpha = 0
            loader.invalidateCurrentHide = true
            loader.isPresenting = true
            
            loader.config(with: loaderLottieConfig)
            keyWindowSafe.addSubview(loader)
            UIView.animate(withDuration: animated ? 0.17 : 0, animations: {
                loader.alpha = 1
            })
            { _ in
                loader.invalidateCurrentHide = false
            }
        }
    }
    
    static func hide(animated: Bool = true) {
        DispatchQueue.main.async {
            guard Loader.shared.isPresenting else {
                return
            }
            
            let loader = Loader.shared
            loader.isPresenting = false
            
            UIView.animate(withDuration: animated ? 0.17 : 0, delay: 0, animations: {
                loader.alpha = 0
            }) { _ in
                if !loader.invalidateCurrentHide {
                    loader.removeFromSuperview()
                }
            }
        }
    }
}

final class Loader: UIView {
    
    private static let shared = Loader(frame: UIScreen.main.bounds)
    
    private var gradientLayer: CAGradientLayer = CAGradientLayer()
    private var lottieView: LottieAnimationView = LottieAnimationView()
    
    private var invalidateCurrentHide: Bool = false
    private var isPresenting: Bool = false
    
    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }
    
    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func layoutSubviews() {
        super.layoutSubviews()
        gradientLayer.frame = bounds
        lottieView.center = CGPoint(x: bounds.width / 2, y: bounds.height / 2)
    }
    
    private func setup() {
        setupLottieView()
        
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(lottieResume),
                                               name: UIApplication.didBecomeActiveNotification,
                                               object: nil)
    }
    
    private func setupGradientLayer() {
        layer.insertSublayer(gradientLayer, at: 0)
    }
    
    private func setupLottieView() {
        lottieView.contentMode = .scaleAspectFit
        addSubview(lottieView)
    }
    
    private func updateStyle(loaderLottieConfig: (loaderName: String, backgroundDimming: Bool)?) {
        guard let loaderLottieConfigSafe = loaderLottieConfig else {
            backgroundColor = .clear
            return
        }
        if loaderLottieConfigSafe.backgroundDimming {
            setupGradientLayer()
            gradientLayer.colors = [UIColor.black.withAlphaComponent(0.4).cgColor,
                                    UIColor.black.withAlphaComponent(0.4).cgColor]
        } else {
            backgroundColor = .clear
        }
        lottieView.bounds.size = CGSize(width: 100, height: 100)
        lottieView.animation = LottieAnimation.named(loaderLottieConfigSafe.loaderName, bundle: .main)
        restart()
    }
    
    func restart() {
        lottieView.stop()
        lottieView.loopMode = .loop
        lottieView.play()
    }
    
    @objc private func lottieResume() {
        guard isPresenting else { return }
        lottieView.play()
    }
    
    func config(with loaderLottieConfig: (loaderName: String, backgroundDimming: Bool)?) {
        updateStyle(loaderLottieConfig: loaderLottieConfig)
    }
}

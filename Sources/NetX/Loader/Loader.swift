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

    static func show(configuration: LoaderConfiguration, animated: Bool = true) {
        guard let window = keyWindow else { return }

        let loader = Loader.shared
        guard !loader.isPresenting else {
            window.bringSubviewToFront(loader)
            return
        }

        loader.frame = window.bounds
        loader.alpha = 0
        loader.invalidateCurrentHide = true
        loader.isPresenting = true
        loader.configure(with: configuration)
        window.addSubview(loader)

        UIView.animate(withDuration: animated ? 0.17 : 0, animations: {
            loader.alpha = 1
        }, completion: { _ in
            loader.invalidateCurrentHide = false
        })
    }

    static func hide(animated: Bool = true) {
        let loader = Loader.shared
        guard loader.isPresenting else { return }
        loader.isPresenting = false

        UIView.animate(withDuration: animated ? 0.17 : 0, delay: 0, animations: {
            loader.alpha = 0
        }, completion: { _ in
            if !loader.invalidateCurrentHide {
                loader.lottieView.stop()
                loader.removeFromSuperview()
            }
        })
    }

    /// The key window of the foreground scene. Uses `UIWindowScene.keyWindow` on iOS 15+.
    private static var keyWindow: UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        guard let scene else { return nil }
        if #available(iOS 15, *) {
            return scene.keyWindow ?? scene.windows.first
        }
        return scene.windows.first(where: \.isKeyWindow) ?? scene.windows.first
    }
}

@MainActor
final class Loader: UIView {

    private static let shared = Loader(frame: UIScreen.main.bounds)

    private let gradientLayer = CAGradientLayer()
    fileprivate let lottieView = LottieAnimationView()

    fileprivate var invalidateCurrentHide = false
    fileprivate var isPresenting = false
    private var currentConfiguration: LoaderConfiguration?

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
        lottieView.center = CGPoint(x: bounds.midX, y: bounds.midY)
    }

    private func setup() {
        lottieView.contentMode = .scaleAspectFit
        lottieView.bounds.size = CGSize(width: 100, height: 100)
        addSubview(lottieView)

        NotificationCenter.default.addObserver(self,
                                               selector: #selector(resumeAnimation),
                                               name: UIApplication.didBecomeActiveNotification,
                                               object: nil)
    }

    fileprivate func configure(with configuration: LoaderConfiguration) {
        if configuration.backgroundDimming {
            if gradientLayer.superlayer == nil {
                layer.insertSublayer(gradientLayer, at: 0)
            }
            gradientLayer.colors = [UIColor.black.withAlphaComponent(0.4).cgColor,
                                    UIColor.black.withAlphaComponent(0.4).cgColor]
            backgroundColor = .clear
        } else {
            gradientLayer.removeFromSuperlayer()
            backgroundColor = .clear
        }

        if currentConfiguration?.animationName != configuration.animationName {
            lottieView.animation = LottieAnimation.named(configuration.animationName, bundle: .main)
        }
        currentConfiguration = configuration
        restart()
    }

    func restart() {
        lottieView.stop()
        lottieView.loopMode = .loop
        lottieView.play()
    }

    @objc private func resumeAnimation() {
        guard isPresenting else { return }
        lottieView.play()
    }
}

//
//  LoaderPresenting.swift
//  NetX
//

import Foundation

/// Appearance of the loader shown while requests are in flight.
public struct LoaderConfiguration: Sendable, Hashable {
    /// Name of a Lottie JSON animation in the main bundle.
    public var animationName: String
    public var backgroundDimming: Bool

    public init(animationName: String, backgroundDimming: Bool = true) {
        self.animationName = animationName
        self.backgroundDimming = backgroundDimming
    }

    init?(lottie: (loaderName: String, backgroundDimming: Bool)?) {
        guard let lottie else { return nil }
        self.init(animationName: lottie.loaderName, backgroundDimming: lottie.backgroundDimming)
    }
}

/// Something able to show and hide a loading indicator. Implement it to replace the built-in Lottie loader
/// (e.g. with a SwiftUI overlay driven by your own state).
public protocol LoaderPresenting: Sendable {
    @MainActor func show(_ configuration: LoaderConfiguration)
    @MainActor func hide()
}

/// Default presenter: full-screen Lottie animation on the key window.
public struct LottieLoaderPresenter: LoaderPresenting {
    public init() {}

    @MainActor
    public func show(_ configuration: LoaderConfiguration) {
        Loader.show(configuration: configuration)
    }

    @MainActor
    public func hide() {
        Loader.hide()
    }
}

/// Reference-counts the requests that want a loader so that it is shown once and hidden only when the last
/// request completes. Hiding is debounced to avoid flicker between chained calls.
actor LoaderCoordinator {
    private let presenter: any LoaderPresenting
    private let hideDelay: TimeInterval
    private var activeCount = 0
    private var isShowing = false
    private var pendingHide: Task<Void, Never>?

    init(presenter: any LoaderPresenting, hideDelay: TimeInterval) {
        self.presenter = presenter
        self.hideDelay = max(0, hideDelay)
    }

    var active: Int { activeCount }

    func begin(_ configuration: LoaderConfiguration) async {
        activeCount += 1
        pendingHide?.cancel()
        pendingHide = nil
        guard !isShowing else { return }
        isShowing = true
        await presenter.show(configuration)
    }

    func end() {
        activeCount = max(0, activeCount - 1)
        guard activeCount == 0, pendingHide == nil else { return }
        pendingHide = Task { [hideDelay] in
            if hideDelay > 0 {
                try? await SystemRetrySleeper().sleep(seconds: hideDelay)
            }
            await self.hideIfIdle()
        }
    }

    func forceHide() async {
        pendingHide?.cancel()
        pendingHide = nil
        activeCount = 0
        guard isShowing else { return }
        isShowing = false
        await presenter.hide()
    }

    private func hideIfIdle() async {
        pendingHide = nil
        guard activeCount == 0, isShowing, !Task.isCancelled else { return }
        isShowing = false
        await presenter.hide()
    }
}

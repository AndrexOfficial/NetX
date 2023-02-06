//
//  FitmentClient.swift
//  NetworkManagerAsyncAwait
//
//  Created by Mapelli, Andrea Maria on 22/09/22.
//

import Foundation
@testable import NetX

protocol FitmentFetchable {
    func getFitment(car: String) async throws -> FitmentModel
    func getFitmentMocked() async throws -> FitmentModel
    func mockedServer<T: Codable>(path: String) async throws -> T
}

final class FitmentClient: FitmentFetchable {
    
    private let networkManager: URLRequestProtocol
    
    init(networkManager: URLRequestProtocol = URLRequestClient.shared) {
        self.networkManager = networkManager
    }
    
    func getFitment(car: String) async throws -> FitmentModel {
        try await networkManager.performURLRequest(FitmentRouter.getFitment(car: car), cacheId: nil, imageData: nil)
    }
    
    func getFitmentMocked() async throws -> FitmentModel {
        try await networkManager.performMockURLRequest(jsonFileName: "fitment-mocked")
    }
    
    func mockedServer<T: Codable>(path: String) async throws -> T {
        try await networkManager.performURLRequest(MockFitmentRouter.mockedServer(path: path), cacheId: nil, imageData: nil)
    }
}

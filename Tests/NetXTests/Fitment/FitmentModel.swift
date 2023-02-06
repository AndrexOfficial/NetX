//
//  FitmentModel.swift
//  NetworkManagerAsyncAwait
//
//  Created by Mapelli, Andrea Maria on 22/09/22.
//

import Foundation

// MARK: - Welcome
struct FitmentModel: Codable {
    let rear, front: Front?
    let brandID: String?

    enum CodingKeys: String, CodingKey {
        case rear, front
        case brandID = "brandId"
    }
}

// MARK: - Front
struct Front: Codable {
    let ipCodes: [IPCode]?
    let runFlat: Bool?
    let marking: String?
    let flagXl: Bool?
    let frontDimWidth, frontDimLoadIndex, frontDimRatio: Int?
    let frontDimSpeedIndex: String?
    let frontDimDiameter: Int?
}

// MARK: - IPCode
struct IPCode: Codable {
    let labelling: Labelling?
    let images: Images?
    let productName, seasonality, nameEXT, carMakerCode: String?
    let carMaker, ipCode: String?
    let specifications: [String: Bool]?
}

// MARK: - Images
struct Images: Codable {
    let picture, logo: String?
    let ecolabel: String?
}

// MARK: - Labelling
struct Labelling: Codable {
    let rollingResistanceClass: String?
    let noisePerformance: Int?
    let wetClass: String?
}

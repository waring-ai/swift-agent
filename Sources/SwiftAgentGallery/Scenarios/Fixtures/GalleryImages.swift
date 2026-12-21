//
//  GalleryImages.swift
//  SwiftAgentGallery
//
//  Images the gallery's tools return, drawn in code so the gallery carries
//  no asset files and every run shows the same picture.
//

import CoreGraphics
import Foundation
import ImageIO

enum GalleryImages {
    /// A PNG bar chart of weekly test coverage, rising from 61% to 78%.
    static let coverageChart: Data = barChart(values: [0.61, 0.64, 0.66, 0.74, 0.78])

    // MARK: - Drawing

    private static func barChart(values: [Double]) -> Data {
        let width = 320
        let height = 200
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return Data() }

        context.setFillColor(CGColor(red: 0.97, green: 0.97, blue: 0.98, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        let margin = 24.0
        let slot = (Double(width) - margin * 2) / Double(values.count)
        for (index, value) in values.enumerated() {
            let barHeight = (Double(height) - margin * 2) * value
            let bar = CGRect(x: margin + slot * Double(index) + slot * 0.2, y: margin, width: slot * 0.6, height: barHeight)
            context.setFillColor(CGColor(red: 0.20, green: 0.45, blue: 0.85, alpha: 1))
            context.fill(bar)
        }
        context.setStrokeColor(CGColor(red: 0.4, green: 0.4, blue: 0.45, alpha: 1))
        context.setLineWidth(1)
        context.strokeLineSegments(between: [CGPoint(x: margin, y: margin), CGPoint(x: Double(width) - margin, y: margin)])

        guard let image = context.makeImage() else { return Data() }
        return png(image)
    }

    private static func png(_ image: CGImage) -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else {
            return Data()
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return Data() }
        return data as Data
    }
}

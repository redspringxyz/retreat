#!/usr/bin/swift

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

private let outputSide = 1024
private let artworkSide = 860

private enum PreparationError: Error {
    case unreadableSource
    case couldNotCreateContext
    case couldNotCreateImage
    case couldNotCreateDestination
    case couldNotWriteDestination
}

private func prepare(source: URL, destination: URL) throws {
    guard
        let imageSource = CGImageSourceCreateWithURL(source as CFURL, nil),
        let sourceImage = CGImageSourceCreateImageAtIndex(imageSource, 0, nil)
    else {
        throw PreparationError.unreadableSource
    }

    guard
        let context = CGContext(
            data: nil,
            width: outputSide,
            height: outputSide,
            bitsPerComponent: 8,
            bytesPerRow: outputSide * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    else {
        throw PreparationError.couldNotCreateContext
    }

    // Apple's macOS production grid gives the primary icon shape substantial
    // breathing room inside its 1024 px canvas. The selected artwork's own
    // rounded rectangle occupies almost its entire source, so drawing the
    // source into an 860 px centered frame places that edge at roughly the
    // grid's 824 px primary-shape boundary. The source's precise antialiased
    // edge remains intact; no second rounded-rectangle mask is imposed.
    let artworkInset = CGFloat(outputSide - artworkSide) / 2
    context.interpolationQuality = .high
    context.draw(
        sourceImage,
        in: CGRect(
            x: artworkInset,
            y: artworkInset,
            width: CGFloat(artworkSide),
            height: CGFloat(artworkSide)
        )
    )

    guard let outputImage = context.makeImage() else {
        throw PreparationError.couldNotCreateImage
    }
    guard
        let imageDestination = CGImageDestinationCreateWithURL(
            destination as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        )
    else {
        throw PreparationError.couldNotCreateDestination
    }
    CGImageDestinationAddImage(imageDestination, outputImage, nil)
    guard CGImageDestinationFinalize(imageDestination) else {
        throw PreparationError.couldNotWriteDestination
    }
}

guard CommandLine.arguments.count == 3 else {
    FileHandle.standardError.write(
        Data("Usage: prepare-app-icon.swift <source.png> <destination.png>\n".utf8)
    )
    exit(64)
}

do {
    try prepare(
        source: URL(fileURLWithPath: CommandLine.arguments[1]),
        destination: URL(fileURLWithPath: CommandLine.arguments[2])
    )
} catch {
    FileHandle.standardError.write(Data("Could not prepare app icon: \(error)\n".utf8))
    exit(1)
}

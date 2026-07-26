#!/usr/bin/swift

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

private let outputSide = 1024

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

    // The source already carries a precise antialiased alpha edge. Drawing it
    // once at Apple's 1024 px master size retains that edge without imposing a
    // guessed rounded-rectangle mask over the original artwork.
    context.interpolationQuality = .high
    context.draw(
        sourceImage,
        in: CGRect(x: 0, y: 0, width: outputSide, height: outputSide)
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

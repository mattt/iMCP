import CoreGraphics
import Foundation
import ImageIO
import JSONSchema
import OSLog
import UniformTypeIdentifiers

private let log = Logger.service("photos")

/// Image output shared by the Photos and Contacts tools.
enum ImageExport {
    static let defaultMaxDimension = 1024
    private static let maxMaxDimension = 4096
    static let jpegQuality = 0.8

    enum Output: String, CaseIterable {
        case image, reference
    }

    static let dimensionProperty: JSONSchema = .integer(
        description: "Length of the longest edge in pixels",
        default: .int(defaultMaxDimension),
        minimum: 1,
        maximum: maxMaxDimension
    )

    static let outputProperty: JSONSchema = .string(
        description: "image returns the image; reference writes the image to a file and returns its file URL",
        default: .string(Output.image.rawValue),
        enum: Output.allCases.map { .string($0.rawValue) }
    )

    static func fullSizeProperty(store: String) -> JSONSchema {
        .boolean(
            description: """
                Only with output set to reference: write the image file as \(store) stores it, at full size, \
                instead of a JPEG that fits maxDimension. \
                This file keeps its metadata, including the GPS coordinates of where the photo was taken.
                """,
            default: false
        )
    }

    static func maxDimension(from arguments: [String: Value]) throws -> Int {
        let dimension = try arguments.integer("maxDimension") ?? defaultMaxDimension
        guard (1 ... maxMaxDimension).contains(dimension) else {
            throw ArgumentError.invalid("maxDimension must be from 1 to \(maxMaxDimension)")
        }
        return dimension
    }

    static func output(from arguments: [String: Value]) throws -> Output {
        guard let output = try arguments.string("output") else { return .image }
        guard let parsed = Output(rawValue: output) else {
            throw ArgumentError.invalid("output must be image or reference")
        }
        return parsed
    }

    static func fullSize(from arguments: [String: Value], output: Output) throws -> Bool {
        let fullSize = try arguments.bool("fullSize") ?? false
        if fullSize, output != .reference {
            throw ArgumentError.invalid("fullSize needs output set to reference")
        }
        return fullSize
    }

    /// The size that fits an image's longest edge to a length, without enlarging it.
    static func targetSize(width: Int, height: Int, maxDimension: Int) -> CGSize {
        guard width > 0, height > 0 else {
            return CGSize(width: maxDimension, height: maxDimension)
        }
        let scale = min(1, Double(maxDimension) / Double(max(width, height)))
        return CGSize(
            width: max(1, (Double(width) * scale).rounded()),
            height: max(1, (Double(height) * scale).rounded())
        )
    }

    // MARK: - Encoding

    /// Draws an image into an sRGB bitmap on white, which drops its metadata and alpha channel.
    static func sRGBImage(_ image: CGImage) throws -> CGImage {
        guard
            let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil,
                width: image.width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            )
        else {
            throw ExportError.encodingFailed
        }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(rect)
        context.draw(image, in: rect)
        guard let result = context.makeImage() else {
            throw ExportError.encodingFailed
        }
        return result
    }

    /// Encodes an image's pixels as a JPEG, with no location or other metadata from the source photo.
    ///
    /// ImageIO still writes a small Exif segment with the color space and dimensions.
    static func jpegData(_ image: CGImage, quality: Double) throws -> Data {
        let data = NSMutableData()
        guard
            let destination = CGImageDestinationCreateWithData(
                data as CFMutableData,
                UTType.jpeg.identifier as CFString,
                1,
                nil
            )
        else {
            throw ExportError.encodingFailed
        }
        let properties = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        CGImageDestinationAddImage(destination, image, properties)
        guard CGImageDestinationFinalize(destination) else {
            throw ExportError.encodingFailed
        }
        return data as Data
    }

    static func jpegResult(
        of image: CGImage,
        id: String,
        output: Output,
        files: ReferenceFiles = referenceFiles,
        connectionID: UUID? = ToolCallContext.connectionID
    ) throws -> Value {
        let data = try jpegData(sRGBImage(image), quality: jpegQuality)
        switch output {
        case .image:
            return .data(mimeType: "image/jpeg", data)
        case .reference:
            let url = try writeReferenceFile(data, pathExtension: "jpg", files: files, connectionID: connectionID)
            return referenceValue(
                id: id,
                url: url,
                encodingFormat: "image/jpeg",
                size: data.count,
                width: image.width,
                height: image.height
            )
        }
    }

    // MARK: - Reference Files

    /// The image files that tools return by reference, in the app's `Library/Caches/Photos` folder.
    static let referenceFiles = ReferenceFiles(
        root: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Photos", isDirectory: true)
    )

    /// The files that tools write for clients to read, in one folder for each connection.
    ///
    /// The server cancels a tool call when its connection closes, but does not wait for the call to end,
    /// so a call can finish writing after the connection's folder is removed.
    /// One lock covers the record of closed connections, the decision to write or keep a file,
    /// and the removal of a folder, so that a close and a write cannot interleave:
    /// a write for a closed connection is refused,
    /// and a streamed file that is complete after the close is removed.
    final class ReferenceFiles: @unchecked Sendable {
        let root: URL
        private let lock = NSLock()
        private var closedConnections: Set<UUID> = []

        init(root: URL) {
            self.root = root
        }

        /// The folder for the files of a connection.
        /// Calls outside a client connection use a folder that is removed at launch.
        func directory(for connectionID: UUID?) -> URL {
            root.appendingPathComponent(connectionID?.uuidString ?? "Unattributed", isDirectory: true)
        }

        /// Writes data to a new file for a connection.
        func write(_ data: Data, pathExtension: String, for connectionID: UUID?) throws -> URL {
            try withLock {
                let url = try createFileLocked(pathExtension: pathExtension, for: connectionID)
                do {
                    try data.write(to: url)
                } catch {
                    removeItem(at: url)
                    throw error
                }
                return url
            }
        }

        /// Creates an empty file for a connection, for data that arrives in parts.
        /// Call ``finish(_:for:)`` when the data is complete, or ``discard(_:)`` when it fails.
        func create(pathExtension: String, for connectionID: UUID?) throws -> URL {
            try withLock { try createFileLocked(pathExtension: pathExtension, for: connectionID) }
        }

        /// Keeps a file that ``create(pathExtension:for:)`` made,
        /// or removes it and throws if its connection closed while it was written.
        func finish(_ url: URL, for connectionID: UUID?) throws {
            try withLock {
                if let connectionID, closedConnections.contains(connectionID) {
                    removeItem(at: url)
                    throw ExportError.connectionClosed
                }
            }
        }

        /// Removes a file whose write failed.
        func discard(_ url: URL) {
            withLock { removeItem(at: url) }
        }

        /// Records that a connection closed, and removes its files.
        func close(_ connectionID: UUID) {
            withLock {
                closedConnections.insert(connectionID)
                removeItem(at: directory(for: connectionID))
            }
        }

        /// Removes every file, which no client can still be reading at launch.
        func removeAll() {
            withLock { removeItem(at: root) }
        }

        private func createFileLocked(pathExtension: String, for connectionID: UUID?) throws -> URL {
            if let connectionID, closedConnections.contains(connectionID) {
                throw ExportError.connectionClosed
            }
            let directory = directory(for: connectionID)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension(pathExtension)
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                throw ExportError.fileNotWritten(url.path)
            }
            return url
        }

        private func withLock<T>(_ body: () throws -> T) rethrows -> T {
            lock.lock()
            defer { lock.unlock() }
            return try body()
        }

        private func removeItem(at url: URL) {
            do {
                try FileManager.default.removeItem(at: url)
            } catch CocoaError.fileNoSuchFile {
                return
            } catch {
                log.error("Failed to remove Photos files at \(url.path): \(error.localizedDescription)")
            }
        }
    }

    static func writeReferenceFile(
        _ data: Data,
        pathExtension: String,
        files: ReferenceFiles = referenceFiles,
        connectionID: UUID? = ToolCallContext.connectionID
    ) throws -> URL {
        try files.write(data, pathExtension: pathExtension, for: connectionID)
    }

    static func referenceValue(
        id: String?,
        url: URL,
        encodingFormat: String?,
        size: Int?,
        width: Int?,
        height: Int?
    ) -> Value {
        var object: [String: Value] = [
            "@context": "https://schema.org",
            "@type": "ImageObject",
            "contentUrl": .string(url.absoluteString),
        ]
        if let id {
            object["@id"] = .string(id)
        }
        if let encodingFormat {
            object["encodingFormat"] = .string(encodingFormat)
        }
        if let size {
            object["contentSize"] = .int(size)
        }
        if let width {
            object["width"] = .int(width)
        }
        if let height {
            object["height"] = .int(height)
        }
        return .object(object)
    }

    enum ExportError: ClientReadableError {
        case encodingFailed
        case fileNotWritten(String)
        case connectionClosed

        var errorDescription: String? {
            switch self {
            case .encodingFailed:
                return "The image could not be encoded"
            case .fileNotWritten(let path):
                return "The file at \(path) could not be written"
            case .connectionClosed:
                return "The client connection closed before the file was written"
            }
        }
    }
}

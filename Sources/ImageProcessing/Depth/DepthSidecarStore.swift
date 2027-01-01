import Foundation

/// Serializable descriptor for a single lossless matte sidecar file.
public struct MatteSidecarDescriptor: Sendable, Equatable, Codable {
    public let kindName: String
    public let width: Int
    public let height: Int
    public let filename: String

    public init(kindName: String, width: Int, height: Int, filename: String) {
        self.kindName = kindName
        self.width = width
        self.height = height
        self.filename = filename
    }
}

/// Linked sidecar manifest connecting a photo asset ID to its lossless Float32 depth map and 8-bit mattes.
public struct DepthSidecarManifest: Sendable, Equatable, Codable {
    public let assetIdentifier: String
    public let createdAt: Date
    public let depthWidth: Int?
    public let depthHeight: Int?
    public let isDisparity: Bool
    public let isFiltered: Bool
    public let isAbsoluteAccuracy: Bool
    public let minFiniteValue: Float
    public let maxFiniteValue: Float
    public let depthFilename: String?
    public let mattes: [MatteSidecarDescriptor]

    public init(
        assetIdentifier: String,
        createdAt: Date = Date(),
        depthWidth: Int?,
        depthHeight: Int?,
        isDisparity: Bool,
        isFiltered: Bool,
        isAbsoluteAccuracy: Bool,
        minFiniteValue: Float,
        maxFiniteValue: Float,
        depthFilename: String?,
        mattes: [MatteSidecarDescriptor]
    ) {
        self.assetIdentifier = assetIdentifier
        self.createdAt = createdAt
        self.depthWidth = depthWidth
        self.depthHeight = depthHeight
        self.isDisparity = isDisparity
        self.isFiltered = isFiltered
        self.isAbsoluteAccuracy = isAbsoluteAccuracy
        self.minFiniteValue = minFiniteValue
        self.maxFiniteValue = maxFiniteValue
        self.depthFilename = depthFilename
        self.mattes = mattes
    }
}

/// Loaded lossless depth and matte sidecar bundle ready for non-destructive refocus and optical bokeh.
public struct LoadedDepthSidecar: Sendable, Equatable {
    public let manifest: DepthSidecarManifest
    public let depthValues: [Float]?
    public let mattePlanes: [String: (width: Int, height: Int, bytes: [UInt8])]

    public init(
        manifest: DepthSidecarManifest,
        depthValues: [Float]?,
        mattePlanes: [String: (width: Int, height: Int, bytes: [UInt8])]
    ) {
        self.manifest = manifest
        self.depthValues = depthValues
        self.mattePlanes = mattePlanes
    }

    public static func == (lhs: LoadedDepthSidecar, rhs: LoadedDepthSidecar) -> Bool {
        guard lhs.manifest == rhs.manifest,
              lhs.depthValues == rhs.depthValues,
              lhs.mattePlanes.keys == rhs.mattePlanes.keys else {
            return false
        }
        for key in lhs.mattePlanes.keys {
            guard let a = lhs.mattePlanes[key], let b = rhs.mattePlanes[key],
                  a.width == b.width, a.height == b.height, a.bytes == b.bytes else {
                return false
            }
        }
        return true
    }
}

/// Actor persisting lossless Float32 depth maps and 8-bit portrait/semantic mattes as linked sidecars.
public actor DepthSidecarStore {
    private let rootDirectory: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(rootDirectory: URL? = nil) {
        if let dir = rootDirectory {
            self.rootDirectory = dir
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.rootDirectory = appSupport.appendingPathComponent("FinalCamDepthSidecars", isDirectory: true)
        }
        self.encoder = JSONEncoder()
        self.encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder.dateEncodingStrategy = .iso8601
        self.decoder = JSONDecoder()
        self.decoder.dateDecodingStrategy = .iso8601
    }

    /// Saves a lossless Float32 depth map and any number of 8-bit matte planes linked to `assetIdentifier`.
    @discardableResult
    public func saveSidecar(
        assetIdentifier: String,
        depthWidth: Int?,
        depthHeight: Int?,
        isDisparity: Bool = true,
        isFiltered: Bool = true,
        isAbsoluteAccuracy: Bool = false,
        depthValues: [Float]?,
        mattes: [(kindName: String, width: Int, height: Int, bytes: [UInt8])]
    ) throws -> DepthSidecarManifest {
        let dir = sidecarDirectory(for: assetIdentifier)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var depthFilename: String? = nil
        var lo: Float = 0.0
        var hi: Float = 0.0

        if let values = depthValues, let w = depthWidth, let h = depthHeight, values.count == w * h, !values.isEmpty {
            depthFilename = "depth.f32bin"
            var rawBytes = Data(capacity: values.count * 4)
            lo = Float.greatestFiniteMagnitude
            hi = -Float.greatestFiniteMagnitude
            for v in values {
                let finite = v.isFinite ? v : 0.0
                lo = min(lo, finite)
                hi = max(hi, finite)
                var leBits = finite.bitPattern.littleEndian
                withUnsafeBytes(of: &leBits) { rawBytes.append(contentsOf: $0) }
            }
            try rawBytes.write(to: dir.appendingPathComponent("depth.f32bin"), options: [.atomic])
        }

        var descriptors: [MatteSidecarDescriptor] = []
        for matte in mattes where matte.bytes.count == matte.width * matte.height && !matte.bytes.isEmpty {
            let safeKind = matte.kindName.replacingOccurrences(of: "/", with: "_")
            let filename = "matte_\(safeKind).u8bin"
            try Data(matte.bytes).write(to: dir.appendingPathComponent(filename), options: [.atomic])
            descriptors.append(
                MatteSidecarDescriptor(kindName: safeKind, width: matte.width, height: matte.height, filename: filename)
            )
        }

        let manifest = DepthSidecarManifest(
            assetIdentifier: assetIdentifier,
            depthWidth: depthFilename != nil ? depthWidth : nil,
            depthHeight: depthFilename != nil ? depthHeight : nil,
            isDisparity: isDisparity,
            isFiltered: isFiltered,
            isAbsoluteAccuracy: isAbsoluteAccuracy,
            minFiniteValue: lo,
            maxFiniteValue: hi,
            depthFilename: depthFilename,
            mattes: descriptors
        )
        let manifestData = try encoder.encode(manifest)
        try manifestData.write(to: dir.appendingPathComponent("depth_meta.json"), options: [.atomic])
        return manifest
    }

    /// Loads the lossless depth and matte sidecars linked to `assetIdentifier`, returning `nil` if none exist.
    public func loadSidecar(for assetIdentifier: String) throws -> LoadedDepthSidecar? {
        let dir = sidecarDirectory(for: assetIdentifier)
        let manifestURL = dir.appendingPathComponent("depth_meta.json")
        guard FileManager.default.fileExists(atPath: manifestURL.path) else {
            return nil
        }

        let manifest = try decoder.decode(DepthSidecarManifest.self, from: Data(contentsOf: manifestURL))
        var loadedDepth: [Float]? = nil
        if let df = manifest.depthFilename, let w = manifest.depthWidth, let h = manifest.depthHeight {
            let data = try Data(contentsOf: dir.appendingPathComponent(df))
            let expected = w * h * 4
            if data.count == expected {
                var floats = [Float](repeating: 0.0, count: w * h)
                data.withUnsafeBytes { rawPtr in
                    for i in 0..<(w * h) {
                        let bits = rawPtr.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)
                        floats[i] = Float(bitPattern: UInt32(littleEndian: bits))
                    }
                }
                loadedDepth = floats
            }
        }

        var loadedMattes: [String: (width: Int, height: Int, bytes: [UInt8])] = [:]
        for desc in manifest.mattes {
            let mData = try Data(contentsOf: dir.appendingPathComponent(desc.filename))
            if mData.count == desc.width * desc.height {
                loadedMattes[desc.kindName] = (desc.width, desc.height, Array(mData))
            }
        }

        return LoadedDepthSidecar(manifest: manifest, depthValues: loadedDepth, mattePlanes: loadedMattes)
    }

    /// Deletes the depth sidecar folder for `assetIdentifier`.
    public func deleteSidecar(for assetIdentifier: String) throws {
        let dir = sidecarDirectory(for: assetIdentifier)
        if FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.removeItem(at: dir)
        }
    }

    private func sidecarDirectory(for assetIdentifier: String) -> URL {
        let safe = assetIdentifier
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        return rootDirectory.appendingPathComponent(safe, isDirectory: true)
    }
}

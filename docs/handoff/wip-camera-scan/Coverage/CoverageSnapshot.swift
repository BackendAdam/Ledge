import Foundation
import simd

/// The grid, frozen.
///
/// Backgrounding, a phone call or a tracking loss must never discard a scan —
/// losing ninety seconds of a user's walk is the worst outcome this feature has,
/// and it is entirely avoidable (docs/CAMERA-SCAN.md §6.5). `CoverageColumn` is
/// POD, so the whole grid is one `memcpy` in each direction.
public struct CoverageSnapshot: Codable, Hashable, Sendable {

    /// Bumped only if `CoverageColumn`'s layout changes. A snapshot from a
    /// previous version is discarded rather than misread.
    public static let currentVersion = 1

    public var version: Int
    public var cellSize: Float
    public var extent: Float
    public var centre: SIMD2<Float>
    public var floorHeight: Float
    public var ceilingHeight: Float
    public var integratedFrameCount: Int
    /// `side × side` columns, verbatim.
    public var columnBytes: Data

    public init(grid: CoverageGrid) {
        let cfg = grid.configuration
        version = Self.currentVersion
        cellSize = cfg.cellSize
        extent = cfg.extent
        centre = cfg.centre
        floorHeight = cfg.floorHeight
        ceilingHeight = cfg.ceilingHeight
        integratedFrameCount = grid.integratedFrameCount
        columnBytes = grid.columns.withUnsafeBufferPointer {
            Data(buffer: $0)
        }
    }

    /// `nil` when the snapshot was written by a different layout or does not
    /// contain a whole number of columns — restoring half a grid would be worse
    /// than starting again, and it would be silent.
    public func restore() -> CoverageGrid? {
        guard version == Self.currentVersion else { return nil }
        var configuration = CoverageGrid.Configuration()
        configuration.cellSize = cellSize
        configuration.extent = extent
        configuration.centre = centre
        configuration.floorHeight = floorHeight
        configuration.ceilingHeight = ceilingHeight

        let stride = MemoryLayout<CoverageColumn>.stride
        let expected = configuration.side * configuration.side
        guard columnBytes.count == expected * stride else { return nil }

        var grid = CoverageGrid(configuration: configuration)
        var restored = [CoverageColumn](repeating: CoverageColumn(), count: expected)
        restored.withUnsafeMutableBytes { destination in
            columnBytes.copyBytes(to: destination.bindMemory(to: UInt8.self))
        }
        grid.replaceColumns(restored, integratedFrameCount: integratedFrameCount)
        return grid
    }
}

extension CoverageGrid {

    public func snapshot() -> CoverageSnapshot { CoverageSnapshot(grid: self) }

    /// Restore path only. Deliberately not a general setter: nothing but a
    /// snapshot has any business replacing the grid wholesale.
    mutating func replaceColumns(_ new: [CoverageColumn], integratedFrameCount: Int) {
        guard new.count == columns.count else { return }
        columns = new
        self.integratedFrameCount = integratedFrameCount
    }
}

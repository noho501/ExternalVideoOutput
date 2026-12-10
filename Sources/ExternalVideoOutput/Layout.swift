import Foundation

/// Arrangement of the three external output tracks.
public enum ExternalVideoLayout {
    /// Track 0 on top; tracks 1 and 2 share the bottom row.
    case horizontal
    /// Tracks 0, 1 and 2 occupy three stacked rows.
    case vertical
}

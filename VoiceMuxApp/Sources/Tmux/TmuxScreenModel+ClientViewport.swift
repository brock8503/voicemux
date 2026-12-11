import Foundation

extension TmuxScreenModel {
    /// The measured `viewport` at tmux's client `size`, its pixel width and height scaled with its columns and rows.
    static func viewport(
        _ viewport: TmuxControlViewport,
        size: TmuxSessionController.ClientSize
    ) -> TmuxControlViewport {
        let measuredColumns = UInt64(max(viewport.columns, 1))
        let pixelWidth = UInt64(viewport.pixelWidth) * UInt64(size.cols) / measuredColumns
        let measuredRows = UInt64(max(viewport.rows, 1))
        let pixelHeight = UInt64(viewport.pixelHeight) * UInt64(size.rows) / measuredRows
        return TmuxControlViewport(
            columns: UInt16(min(size.cols, UInt32(UInt16.max))),
            rows: UInt16(min(size.rows, UInt32(UInt16.max))),
            pixelWidth: UInt32(min(pixelWidth, UInt64(UInt32.max))),
            pixelHeight: UInt32(min(pixelHeight, UInt64(UInt32.max)))
        )
    }
}

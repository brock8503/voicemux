import SwiftUI
import UIKit

extension View {
    /// Applies `transform` to the view, to split a long modifier chain into parts.
    func applying<Result: View>(@ViewBuilder _ transform: (Self) -> Result) -> Result {
        transform(self)
    }
}

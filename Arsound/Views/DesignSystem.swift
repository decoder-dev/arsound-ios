import SwiftUI

extension View {
    /// In dark appearance, selected tabs and links use a brighter tint. A separate
    /// ink for filled buttons keeps their white labels readable in both appearances.
    func arsoundPrimaryAction() -> some View {
        buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(Color("ActionFill"))
            .foregroundStyle(.white)
    }
}

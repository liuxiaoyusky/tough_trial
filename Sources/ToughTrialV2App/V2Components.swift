import SwiftUI

struct V2IconButton: View {
    let systemName: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(V2Theme.ink)
                .frame(width: 40, height: 40)
                .background(V2Theme.panel)
                .clipShape(Circle())
                .overlay(
                    Circle().stroke(V2Theme.line, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }
}

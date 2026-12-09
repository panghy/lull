import SwiftUI

/// The planner's "call your doctor" line (`safety: "doctor"`): visible and plain, never styled as a normal reply.
struct DoctorLine: View {
    let text: String
    var onDismiss: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "cross.case.fill").foregroundStyle(Theme.coral).padding(.top, 2)
            Text(text).font(Theme.ui(15, weight: .medium)).foregroundStyle(Theme.text)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let onDismiss {
                Button(action: onDismiss) { Image(systemName: "xmark").font(.system(size: 13, weight: .bold)) }
                    .frame(width: 32, height: 32).accessibilityLabel("Dismiss").accessibilityIdentifier("doctorDismiss")
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16).fill(Theme.coral.opacity(0.18)))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.coral.opacity(0.7)))
        .accessibilityElement(children: .contain).accessibilityIdentifier("doctorLine")
    }
}

import BambooKit
import SwiftUI

/// Diagonal stripes in the group colour with the group name.
struct GroupBanner: View {
    let group: ConnectionGroup

    var body: some View {
        let color = RGB.of(group)
        Text(group.name.uppercased())
            .font(.system(size: 11, weight: .heavy))
            .tracking(2)
            .lineLimit(1)
            .foregroundStyle(Color(color.readableText))
            .padding(.horizontal, 10)
            .background(Color(color), in: .capsule)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 3)
            .background {
                Canvas { context, size in
                    context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(color)))
                    for x in stride(from: -size.height, to: size.width, by: 24) {
                        var stripe = Path()
                        stripe.move(to: CGPoint(x: x, y: size.height))
                        stripe.addLine(to: CGPoint(x: x + size.height, y: 0))
                        stripe.addLine(to: CGPoint(x: x + size.height + 12, y: 0))
                        stripe.addLine(to: CGPoint(x: x + 12, y: size.height))
                        context.fill(stripe, with: .color(.black.opacity(0.22)))
                    }
                }
            }
    }
}

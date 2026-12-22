import BambooKit
import SwiftUI

struct EngineBadge: View {
    let engine: Engine

    private var color: RGB {
        let hex = switch engine {
        case .mariadb: "#4A90D9"
        case .clickhouse: "#F2C94C"
        case .redis: "#EF6F61"
        case .elasticsearch: "#B5D334"
        }
        return RGB(hex: hex) ?? .white
    }

    var body: some View {
        Text(engine.badge)
            .font(.system(size: 9, weight: .bold, design: .monospaced))
            .foregroundStyle(Color(color.readableText))
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(Color(color), in: .rect(cornerRadius: 4))
    }
}

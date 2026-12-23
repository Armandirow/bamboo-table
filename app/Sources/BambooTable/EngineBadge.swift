import BambooKit
import SwiftUI

struct EngineBadge: View {
    let engine: Engine

    private var color: RGB {
        let hex = switch engine {
        case .mariadb: "#3F7FC4"
        case .clickhouse: "#B88F10"
        case .redis: "#C9483F"
        case .elasticsearch: "#8A5FC4"
        }
        return RGB(hex: hex) ?? .white
    }

    var body: some View {
        Text(engine.badge)
            .font(.system(size: 9, weight: .bold, design: .monospaced))
            .foregroundStyle(Color(color.readableText))
            .frame(width: 30)
            .padding(.vertical, 2)
            .background(Color(color), in: .rect(cornerRadius: 4))
    }
}

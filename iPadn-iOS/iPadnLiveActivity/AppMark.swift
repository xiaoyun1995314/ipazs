import SwiftUI

/// Draw the ipazs mark directly in SwiftUI so the Live Activity icon
/// does not depend on decoding a large embedded PNG in the widget extension.
enum AppMark {
    static var image: Image { Image(systemName: "app.fill") }
}

/// Compact, self-contained ipazs brand mark for Live Activities.
struct AppMarkView: View {
    var size: CGFloat

    private var cornerRadius: CGFloat { size * 0.225 }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.02, green: 0.48, blue: 1.0),
                            Color(red: 0.02, green: 0.20, blue: 0.72),
                            Color(red: 0.01, green: 0.06, blue: 0.30)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

            // The luminous orbital stroke is a simplified version of the
            // blue ring used in the ipazs app icon.
            Ellipse()
                .stroke(
                    LinearGradient(
                        colors: [
                            Color(red: 0.18, green: 0.82, blue: 1.0),
                            Color(red: 0.22, green: 0.42, blue: 1.0),
                            Color(red: 0.04, green: 0.72, blue: 1.0)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: max(1.2, size * 0.075)
                )
                .frame(width: size * 0.88, height: size * 0.43)
                .rotationEffect(.degrees(-24))

            Text("iP")
                .font(.system(size: size * 0.58, weight: .black, design: .rounded))
                .italic()
                .foregroundStyle(
                    LinearGradient(
                        colors: [.white, Color(red: 0.66, green: 0.86, blue: 1.0)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .shadow(color: .black.opacity(0.22), radius: size * 0.025, y: size * 0.02)
                .minimumScaleFactor(0.5)
                .lineLimit(1)

            if size >= 32 {
                VStack {
                    Spacer()
                    Text("ipazs")
                        .font(.system(size: size * 0.16, weight: .bold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.96))
                        .padding(.bottom, size * 0.09)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .accessibilityLabel("ipazs")
    }
}

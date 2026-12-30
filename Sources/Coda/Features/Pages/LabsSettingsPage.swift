import SwiftUI

/// Dedicated second-level Settings page for experimental features across macOS, iPadOS, and iOS.
struct LabsSettingsPage: View {
    @EnvironmentObject private var settings: SettingsManager

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Group {
                    SettingsPageHeader("实验性功能")

                    equalizerSection
                }
                .pageFormRows()
            }
            .pageFormStyle()
            .nativeTabBarScrolling()
        }
        .navigationTitle("实验性功能")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    @ViewBuilder
    private var equalizerSection: some View {
        Section {
            Toggle(isOn: $settings.equalizerFeatureEnabled) {
                VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                    Text("音效均衡器")
                    Text("在播放页底部显示音效入口")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityLabel("音效均衡器")
            .accessibilityIdentifier("equalizerFeatureToggle")
        } header: {
            Text("音效")
        } footer: {
            Text("关闭后还原原声，保留已有预设。")
        }
    }
}

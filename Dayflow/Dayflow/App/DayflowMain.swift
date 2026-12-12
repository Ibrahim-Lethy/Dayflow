import AppKit

/// The entry point. Dayflow's own executable doubles as the Privacy Shield helper process
/// (`PrivacyShieldHelper`): started with its flag, it runs the text check and never shows any UI.
@main
enum DayflowMain {
  @MainActor
  static func main() {
    if CommandLine.arguments.contains(PrivacyShieldHelper.launchArgument) {
      PrivacyShieldHelper.runHelperProcess()
    }
    #if DEBUG
      // Hosted unit tests need an app run loop without launching recording or background services.
      let environment = ProcessInfo.processInfo.environment
      if environment["XCTestConfigurationFilePath"] != nil || environment["XCTestBundlePath"] != nil {
        NSApplication.shared.run()
        return
      }
    #endif
    DayflowApp.main()
  }
}

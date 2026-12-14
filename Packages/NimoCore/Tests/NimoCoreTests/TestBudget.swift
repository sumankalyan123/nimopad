import Foundation

/// A time limit for speed tests: as written on a Mac, four times as long on a shared CI
/// machine (CI or NIMO_CI set), which is slower and busier.
func budget(_ limit: Duration) -> Duration {
    let env = ProcessInfo.processInfo.environment
    return env["NIMO_CI"] == nil && env["CI"] == nil ? limit : limit * 4
}

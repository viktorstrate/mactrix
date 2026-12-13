import Foundation
import Testing

@testable import MactrixApp

struct AppVersionTests {
  let utc = TimeZone(identifier: "UTC")!

  @Test func ciBuild() {
    let version = AppVersion(
      info: [
        "CFBundleShortVersionString": "0.4.0",
        "CFBundleVersion": "123.2",
        "MactrixGitCommit": "b913c0d123456789",
        "MactrixBuildConfiguration": "Release",
        "MactrixSourceDate": "2026-12-13T14:02:31Z",
        "DTXcode": "2700",
        "DTXcodeBuild": "27A266a",
        "DTSDKName": "macosx27.0",
      ], timeZone: utc)
    #expect(version.displayVersion == "0.4.0 (b913c0d)")
    #expect(version.build == "123.2")
    #expect(
      version.credits == "Release build · 2026-12-13 14:02 · Xcode 27.0 (27A266a) · macOS 27.0 SDK")
  }

  @Test func localBuild() {
    let version = AppVersion(
      info: [
        "CFBundleShortVersionString": "0.7.0",
        "CFBundleVersion": "1",
        "MactrixGitCommit": "abe235919d25ebb12d990b7833595380cf22f490",
        "MactrixGitDirty": false,
        "MactrixBuildLocal": true,
        "MactrixBuildConfiguration": "Debug",
        "MactrixSourceDate": "2026-12-13T14:02:31Z",
        "DTXcode": "1641",
        "DTSDKName": "macosx15.4",
      ], timeZone: utc)
    #expect(version.displayVersion == "0.7.0 (abe2359)")
    #expect(version.build == "1")
    #expect(
      version.credits == "Local Debug build · 2026-12-13 14:02 · Xcode 16.4.1 · macOS 15.4 SDK")
  }

  @Test func dirtyLocalBuild() {
    let version = AppVersion(info: [
      "CFBundleShortVersionString": "0.7.0",
      "MactrixGitCommit": "abe235919d25ebb12d990b7833595380cf22f490",
      "MactrixGitDirty": true,
    ])
    #expect(version.displayVersion == "0.7.0 (abe2359-dirty)")
  }

  @Test func localBuildWithoutGit() {
    let version = AppVersion(info: [
      "CFBundleShortVersionString": "0.0.0",
      "MactrixGitCommit": "local",
      "MactrixBuildLocal": true,
      "MactrixBuildConfiguration": "Debug",
    ])
    #expect(version.displayVersion == "0.0.0 (local)")
    #expect(version.credits == "Local Debug build")
  }

  @Test func missingMetadata() {
    #expect(AppVersion(info: [:]).displayVersion == "Development")
    #expect(AppVersion(info: [:]).build.isEmpty)
    #expect(AppVersion(info: [:]).credits.isEmpty)
    #expect(AppVersion(info: ["CFBundleShortVersionString": "0.4.0"]).displayVersion == "0.4.0")
    #expect(
      AppVersion(info: ["MactrixGitCommit": "$(MACTRIX_GIT_COMMIT)"]).displayVersion
        == "Development")
    #expect(
      AppVersion(info: [
        "MactrixBuildConfiguration": "$(CONFIGURATION)",
        "MactrixSourceDate": "not a date",
        "DTXcode": "abc",
        "DTSDKName": "iphoneos27.0",
      ]).credits.isEmpty)
  }
}

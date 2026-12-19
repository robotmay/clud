defmodule Clud.AppBuildParserTest do
  use ExUnit.Case, async: true

  alias Clud.Files.AppBuildParser

  describe "parse_filename/2" do
    test "parses semver, v-prefix, macOS Apple Silicon DMG, and Intel DMG" do
      arm = AppBuildParser.parse_filename("Pellicle-v1.2.3-arm64.dmg")
      assert arm.version == "1.2.3"
      assert arm.version_core == [1, 2, 3]
      assert arm.channel == :stable
      assert arm.platform == :macos
      assert arm.arch == :arm64
      assert arm.ext == "dmg"
      assert arm.format == "DMG"
      assert AppBuildParser.arch_label(arm.arch, arm.platform) == "Apple Silicon"
      refute arm.auxiliary?

      intel = AppBuildParser.parse_filename("Pellicle-1.2.3-x86_64.dmg")
      assert intel.version == "1.2.3"
      assert intel.platform == :macos
      assert intel.arch == :x86_64
      assert AppBuildParser.arch_label(intel.arch, intel.platform) == "Intel"
    end

    test "parses 2-part and 4-part versions and compound extensions" do
      two_part = AppBuildParser.parse_filename("Tool-2.4-universal.app.zip")
      assert two_part.version == "2.4"
      assert two_part.version_core == [2, 4]
      assert two_part.platform == :macos
      assert two_part.arch == :universal
      assert two_part.ext == "app.zip"
      assert two_part.format == "ZIP (.app)"

      four_part = AppBuildParser.parse_filename("App-1.2.3.4-win64-setup.exe")
      assert four_part.version == "1.2.3.4"
      assert four_part.version_core == [1, 2, 3, 4]
      assert four_part.platform == :windows
      assert four_part.arch == :x86_64
      assert four_part.ext == "exe"
      assert four_part.format == "Installer (EXE)"

      tar = AppBuildParser.parse_filename("cli-0.9.1-linux-aarch64.tar.gz")
      assert tar.version == "0.9.1"
      assert tar.platform == :linux
      assert tar.arch == :arm64
      assert tar.ext == "tar.gz"
      assert tar.format == "TAR.GZ"
    end

    test "parses prerelease channels and build numbers across formats" do
      plus_build = AppBuildParser.parse_filename("MyApp-1.2.0-beta.2+build.45-mac-arm64.dmg")
      assert plus_build.version == "1.2.0-beta.2"
      assert plus_build.prerelease == "beta.2"
      assert plus_build.channel == :beta
      assert plus_build.build == "45"

      paren_build = AppBuildParser.parse_filename("MyApp-1.2.0 (108)-universal.pkg")
      assert paren_build.version == "1.2.0"
      assert paren_build.build == "108"
      assert paren_build.channel == :stable
      assert paren_build.platform == :macos
      assert paren_build.arch == :universal

      tok_build = AppBuildParser.parse_filename("MyApp-2.0.0-rc.1_b912_amd64.AppImage")
      assert tok_build.version == "2.0.0-rc.1"
      assert tok_build.channel == :rc
      assert tok_build.build == "912"
      assert tok_build.platform == :linux
      assert tok_build.arch == :x86_64
      assert tok_build.ext == "appimage"
      assert tok_build.format == "AppImage"

      bare_build = AppBuildParser.parse_filename("MyApp-3.1.4-20261219-arm64.apk")
      assert bare_build.version == "3.1.4"
      assert bare_build.build == "20261219"
      assert bare_build.platform == :android
      assert bare_build.arch == :arm64

      nightly = AppBuildParser.parse_filename("MyApp-nightly-win-x64-portable.exe")
      assert nightly.version == nil
      assert nightly.channel == :nightly
      assert nightly.platform == :windows
      assert nightly.arch == :x86_64
      assert nightly.format == "Portable EXE"
    end

    test "does not treat 64-bit or OS/SDK numbers as version or build" do
      win64 = AppBuildParser.parse_filename("MyApp-1.2.3-64-bit.exe")
      assert win64.version == "1.2.3"
      assert win64.build == nil
      assert win64.arch == :x86_64

      os_ver = AppBuildParser.parse_filename("MyApp-macos14.2-1.5.0-arm64.dmg")
      assert os_ver.version == "1.5.0"
      assert os_ver.platform == :macos
      assert os_ver.arch == :arm64

      sdk_only = AppBuildParser.parse_filename("MyApp-ubuntu22.04-x86_64.deb")
      assert sdk_only.version == nil
      assert sdk_only.platform == :linux
      assert sdk_only.arch == :x86_64
      assert sdk_only.format == "DEB"
    end

    test "falls back to subfolder name for missing version or build" do
      parsed = AppBuildParser.parse_filename("MyApp-arm64.dmg", folder_name: "v1.4.0+88")
      assert parsed.version == "1.4.0"
      assert parsed.version_core == [1, 4, 0]
      assert parsed.build == "88"
      assert parsed.platform == :macos
      assert parsed.arch == :arm64
    end

    test "detects auxiliary checksums, signatures, and update manifests" do
      for name <- [
            "SHA256SUMS",
            "SHA256SUMS.txt",
            "MyApp-1.0.dmg.sha256",
            "MyApp-1.0.dmg.sig",
            "latest-mac.yml",
            "appcast.xml",
            "MyApp-1.0.exe.blockmap"
          ] do
        assert AppBuildParser.parse_filename(name).auxiliary?, "expected #{name} to be auxiliary"
      end
    end
  end

  describe "compare_releases/2" do
    test "orders numeric semver, prereleases, and build numbers accurately" do
      r_1_2 = %{version_core: [1, 2, 0], channel: :stable, prerelease: nil, build: nil}
      r_1_10 = %{version_core: [1, 10, 0], channel: :stable, prerelease: nil, build: nil}
      r_1_2_rc = %{version_core: [1, 2, 0], channel: :rc, prerelease: "rc.1", build: nil}
      r_1_2_b2 = %{version_core: [1, 2, 0], channel: :beta, prerelease: "beta.2", build: nil}
      r_1_2_b10 = %{version_core: [1, 2, 0], channel: :beta, prerelease: "beta.10", build: nil}
      r_1_2_bld45 = %{version_core: [1, 2, 0], channel: :stable, prerelease: nil, build: "45"}
      r_1_2_bld42 = %{version_core: [1, 2, 0], channel: :stable, prerelease: nil, build: "42"}

      assert AppBuildParser.compare_releases(r_1_10, r_1_2) == :gt
      assert AppBuildParser.compare_releases(r_1_2, r_1_2_rc) == :gt
      assert AppBuildParser.compare_releases(r_1_2_rc, r_1_2_b10) == :gt
      assert AppBuildParser.compare_releases(r_1_2_b10, r_1_2_b2) == :gt
      assert AppBuildParser.compare_releases(r_1_2_bld45, r_1_2_bld42) == :gt
      assert AppBuildParser.compare_releases(r_1_2_bld42, r_1_2) == :gt
    end
  end

  describe "detect_visitor_platform/2" do
    test "prefers Sec-CH-UA-Platform and falls back to User-Agent" do
      assert AppBuildParser.detect_visitor_platform("Mozilla/5.0", ~s("macOS")) == :macos

      assert AppBuildParser.detect_visitor_platform("Mozilla/5.0 (Windows NT 10.0; Win64)", nil) ==
               :windows

      assert AppBuildParser.detect_visitor_platform(
               "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0)",
               nil
             ) == :macos

      assert AppBuildParser.detect_visitor_platform("Mozilla/5.0 (X11; Linux x86_64)", nil) ==
               :linux

      assert AppBuildParser.detect_visitor_platform(
               "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0)",
               nil
             ) == :ios

      assert AppBuildParser.detect_visitor_platform(
               "Mozilla/5.0 (Linux; Android 14; Pixel 8)",
               nil
             ) == :android

      assert AppBuildParser.detect_visitor_platform("curl/8.4.0", nil) == nil
    end
  end
end

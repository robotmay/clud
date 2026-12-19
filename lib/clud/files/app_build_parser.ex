defmodule Clud.Files.AppBuildParser do
  @moduledoc """
  Parses application build metadata (version, prerelease channel, build number,
  platform, architecture, and package format) from filenames and release subfolder names.
  """

  alias Clud.Files.StoredFile

  @auxiliary_exact_names MapSet.new([
                           "checksums",
                           "checksums.txt",
                           "sha256sums",
                           "sha256sums.txt",
                           "sha512sums",
                           "sha512sums.txt",
                           "md5sums",
                           "latest.yml",
                           "latest-mac.yml",
                           "latest-linux.yml",
                           "latest-linux-arm64.yml",
                           "appcast.xml",
                           "release-notes.txt",
                           "release-notes.md",
                           "changelog.md"
                         ])

  @auxiliary_suffixes [
    ".sha256sum",
    ".sha256",
    ".sha512",
    ".sha1",
    ".md5",
    ".sig",
    ".asc",
    ".minisig",
    ".blockmap",
    ".spdx.json",
    ".cdx.json",
    ".dsym.zip",
    ".sbom",
    ".spdx"
  ]

  # Ordered longest/most-specific first so compound extensions match before single ones.
  @compound_extensions [
    {".app.tar.gz", "app.tar.gz", "TAR.GZ (.app)", :macos},
    {".app.zip", "app.zip", "ZIP (.app)", :macos},
    {".pkg.tar.zst", "pkg.tar.zst", "Arch PKG", :linux},
    {".pkg.tar.xz", "pkg.tar.xz", "Arch PKG", :linux},
    {".tar.gz", "tar.gz", "TAR.GZ", nil},
    {".tgz", "tgz", "TAR.GZ", nil},
    {".tar.xz", "tar.xz", "TAR.XZ", nil},
    {".tar.bz2", "tar.bz2", "TAR.BZ2", nil},
    {".tar.zst", "tar.zst", "TAR.ZST", nil},
    {".appxbundle", "appxbundle", "APPX Bundle", :windows},
    {".appimage", "appimage", "AppImage", :linux},
    {".flatpak", "flatpak", "Flatpak", :linux},
    {".dmg", "dmg", "DMG", :macos},
    {".pkg", "pkg", "PKG", :macos},
    {".exe", "exe", :exe, :windows},
    {".msi", "msi", "MSI", :windows},
    {".msix", "msix", "MSIX", :windows},
    {".appx", "appx", "APPX", :windows},
    {".deb", "deb", "DEB", :linux},
    {".rpm", "rpm", "RPM", :linux},
    {".snap", "snap", "Snap", :linux},
    {".apk", "apk", "APK", :android},
    {".aab", "aab", "AAB", :android},
    {".ipa", "ipa", "IPA", :ios},
    {".zip", "zip", "ZIP", nil},
    {".7z", "7z", "7Z", nil},
    {".jar", "jar", "JAR", nil},
    {".vsix", "vsix", "VSIX", nil}
  ]

  @arch_patterns [
    {:universal,
     ~r/(?:^|[-_.\s()+])(?:universal2|universal|fat|multiarch|all-arch)(?=$|[-_.\s()+])/i},
    {:arm64,
     ~r/(?:^|[-_.\s()+])(?:apple[-_.\s]?silicon|arm64e|arm64[-_]?v8a|arm64|aarch64|silicon)(?=$|[-_.\s()+])/i},
    {:x86_64,
     ~r/(?:^|[-_.\s()+])(?:x86[-_]?64|amd64|x64|win64|intel|64[-_]?bit)(?=$|[-_.\s()+])/i},
    {:armv7,
     ~r/(?:^|[-_.\s()+])(?:armeabi[-_]?v7a|armv7l|armv7hf|armv7|armhf|arm32)(?=$|[-_.\s()+])/i},
    {:x86, ~r/(?:^|[-_.\s()+])(?:i[3456]86|ia32|x86|win32|32[-_]?bit)(?=$|[-_.\s()+])/i},
    {:riscv64, ~r/(?:^|[-_.\s()+])riscv64(?=$|[-_.\s()+])/i}
  ]

  @platform_patterns [
    {:ios, ~r/(?:^|[-_.\s()+])(?:ios\d*|iphoneos|iphonesimulator|ipados)(?=$|[-_.\s()+])/i},
    {:android, ~r/(?:^|[-_.\s()+])android(?=$|[-_.\s()+])/i},
    {:macos,
     ~r/(?:^|[-_.\s()+])(?:macos\d*|macosx|osx|darwin|apple[-_.\s]?silicon|mac)(?=$|[-_.\s()+])/i},
    {:windows, ~r/(?:^|[-_.\s()+])(?:windows|win64|win32|win|mingw|msvc)(?=$|[-_.\s()+])/i},
    {:linux,
     ~r/(?:^|[-_.\s()+])(?:linux|ubuntu|debian|fedora|alpine|archlinux|musl|gnu|appimage|flatpak)(?=$|[-_.\s()+])/i}
  ]

  @os_sdk_version_mask_regex ~r/(?:^|(?<=[-_.\s()+]))(?:macos|osx|ios|win|ubuntu|debian|android|python|node|qt|jdk|glibc)\d+(?:\.\d+)*/i
  @version_regex ~r/(?:^|[-_.\s])v?(\d+\.\d+(?:\.\d+){0,2})(?:[-._]((?:alpha|beta|rc|pre|preview|dev|canary|nightly|snapshot)(?:[-._]?\d+(?:\.\d+)*)?))?(?=$|[-_.\s()+])/i
  @channel_token_regex ~r/(?:^|[-_.\s()+])(nightly|canary|alpha|beta|rc|pre|preview|dev|snapshot)(?:[-._]?\d+)?(?=$|[-_.\s()+])/i

  @platform_ranks %{macos: 1, windows: 2, linux: 3, ios: 4, android: 5, nil: 99}
  @arch_ranks %{universal: 1, arm64: 2, x86_64: 3, x86: 4, armv7: 5, riscv64: 6, nil: 99}
  @format_ranks %{
    "dmg" => 1,
    "pkg" => 2,
    "app.zip" => 3,
    "app.tar.gz" => 4,
    "msi" => 1,
    "msix" => 2,
    "exe" => 3,
    "appxbundle" => 4,
    "appx" => 5,
    "appimage" => 1,
    "deb" => 2,
    "rpm" => 3,
    "flatpak" => 4,
    "snap" => 5,
    "pkg.tar.zst" => 6,
    "pkg.tar.xz" => 7,
    "tar.gz" => 8,
    "tgz" => 8,
    "tar.xz" => 9,
    "ipa" => 1,
    "apk" => 1,
    "aab" => 2,
    "zip" => 20,
    "7z" => 21
  }

  @channel_stability %{
    stable: 5,
    rc: 4,
    beta: 3,
    alpha: 2,
    prerelease: 2,
    nightly: 1
  }

  @doc """
  Parses build metadata from a `%StoredFile{}` struct.
  """
  def parse_file(%StoredFile{filename: filename}, opts \\ []) do
    parse_filename(filename, opts)
  end

  @doc """
  Parses build metadata from a filename string.
  Accepts `folder_name: string | nil` in `opts` for release subfolder fallback.
  """
  def parse_filename(filename, opts \\ []) when is_binary(filename) do
    folder_name = Keyword.get(opts, :folder_name)
    aux? = auxiliary_filename?(filename)
    {stem, ext, format, ext_platform} = split_extension(filename)

    arch = detect_arch(stem)
    platform = detect_platform(stem) || ext_platform

    file_ver = extract_version_info(stem)

    folder_ver =
      if is_binary(folder_name) and String.trim(folder_name) != "" do
        extract_version_info(String.trim(folder_name))
      else
        %{version: nil, version_core: nil, prerelease: nil, build: nil, channel: :stable}
      end

    {version, version_core, prerelease} =
      if file_ver.version do
        {file_ver.version, file_ver.version_core, file_ver.prerelease}
      else
        {folder_ver.version, folder_ver.version_core, folder_ver.prerelease}
      end

    build = file_ver.build || folder_ver.build

    channel =
      cond do
        file_ver.channel != :stable -> file_ver.channel
        folder_ver.channel != :stable -> folder_ver.channel
        true -> :stable
      end

    %{
      version: version,
      version_core: version_core,
      prerelease: prerelease,
      channel: channel,
      build: build,
      platform: platform,
      arch: arch,
      ext: ext,
      format: format,
      auxiliary?: aux?
    }
  end

  @doc """
  Extracts version, prerelease, channel, and build info from a folder name
  without stripping dotted numeric suffixes as file extensions.
  """
  def parse_folder_name(folder_name) when is_binary(folder_name) do
    extract_version_info(String.trim(folder_name))
  end

  def parse_folder_name(_),
    do: %{version: nil, version_core: nil, prerelease: nil, build: nil, channel: :stable}

  @doc """
  Compares two release maps (with `:version_core`, `:channel`, `:prerelease`, `:build`, `:latest_uploaded_at`, and optional `:display_version`/`:label`), returning `:gt`, `:eq`, or `:lt` where `:gt` means `a` is newer than `b`.
  """
  def compare_releases(a, b) do
    a_has_ver = is_list(a.version_core) and a.version_core != []
    b_has_ver = is_list(b.version_core) and b.version_core != []

    cond do
      a_has_ver and not b_has_ver ->
        :gt

      not a_has_ver and b_has_ver ->
        :lt

      a_has_ver and b_has_ver ->
        with :eq <- compare_version_cores(a.version_core, b.version_core),
             :eq <- compare_channels(a[:channel] || :stable, b[:channel] || :stable),
             :eq <- compare_prereleases(a[:prerelease], b[:prerelease]),
             :eq <- compare_builds(a[:build], b[:build]) do
          compare_timestamps(a[:latest_uploaded_at], b[:latest_uploaded_at])
        end

      true ->
        with :eq <- compare_builds(a[:build], b[:build]) do
          compare_timestamps(a[:latest_uploaded_at], b[:latest_uploaded_at])
        end
    end
  end

  def platform_label(:macos), do: "macOS"
  def platform_label(:windows), do: "Windows"
  def platform_label(:linux), do: "Linux"
  def platform_label(:ios), do: "iOS"
  def platform_label(:android), do: "Android"
  def platform_label(_), do: "Other"

  def arch_label(:arm64, :macos), do: "Apple Silicon"
  def arch_label(:x86_64, :macos), do: "Intel"
  def arch_label(:universal, _), do: "Universal"
  def arch_label(:arm64, _), do: "ARM64"
  def arch_label(:x86_64, _), do: "x86_64"
  def arch_label(:x86, _), do: "x86 (32-bit)"
  def arch_label(:armv7, _), do: "ARMv7"
  def arch_label(:riscv64, _), do: "RISC-V 64"
  def arch_label(_, _), do: nil

  def channel_label(:stable), do: nil
  def channel_label(:rc), do: "RC"
  def channel_label(:beta), do: "Beta"
  def channel_label(:alpha), do: "Alpha"
  def channel_label(:nightly), do: "Nightly"
  def channel_label(:prerelease), do: "Pre-release"
  def channel_label(_), do: nil

  def platform_rank(platform), do: Map.get(@platform_ranks, platform, 99)
  def arch_rank(arch), do: Map.get(@arch_ranks, arch, 99)
  def format_rank(nil), do: 99
  def format_rank(ext), do: Map.get(@format_ranks, String.downcase(ext), 50)

  @doc """
  Normalizes query parameter values for `?platform=`.
  """
  def normalize_platform(nil), do: nil

  def normalize_platform(val) when is_atom(val) do
    if val in [:macos, :windows, :linux, :ios, :android], do: val, else: nil
  end

  def normalize_platform(val) when is_binary(val) do
    case val |> String.trim() |> String.downcase() do
      s when s in ["macos", "mac", "osx", "macosx", "darwin"] -> :macos
      s when s in ["windows", "win", "win32", "win64"] -> :windows
      s when s in ["linux", "ubuntu", "debian", "fedora"] -> :linux
      s when s in ["ios", "iphoneos", "ipados"] -> :ios
      "android" -> :android
      _ -> nil
    end
  end

  def normalize_platform(_), do: nil

  @doc """
  Normalizes query parameter values for `?arch=`.
  """
  def normalize_arch(nil), do: nil

  def normalize_arch(val) when is_atom(val) do
    if val in [:universal, :arm64, :x86_64, :x86, :armv7, :riscv64], do: val, else: nil
  end

  def normalize_arch(val) when is_binary(val) do
    case val |> String.trim() |> String.downcase() do
      s when s in ["universal", "universal2", "fat"] -> :universal
      s when s in ["arm64", "aarch64", "apple-silicon", "apple_silicon", "silicon"] -> :arm64
      s when s in ["x86_64", "x86-64", "amd64", "x64", "intel"] -> :x86_64
      s when s in ["x86", "ia32", "i386", "i686", "32-bit", "32bit"] -> :x86
      s when s in ["armv7", "armv7l", "armhf", "arm32"] -> :armv7
      "riscv64" -> :riscv64
      _ -> nil
    end
  end

  def normalize_arch(_), do: nil

  @doc """
  Normalizes query parameter values for `?ext=`.
  """
  def normalize_ext(nil), do: nil

  def normalize_ext(val) when is_binary(val) do
    trimmed = val |> String.trim() |> String.trim_leading(".") |> String.downcase()
    if trimmed == "", do: nil, else: trimmed
  end

  def normalize_ext(_), do: nil

  @doc """
  Best-effort detection of a visitor's OS platform from `Sec-CH-UA-Platform` and `User-Agent`.
  """
  def detect_visitor_platform(user_agent, sec_ch_ua_platform \\ nil) do
    ch =
      case sec_ch_ua_platform do
        s when is_binary(s) -> s |> String.trim() |> String.trim(~s(")) |> String.downcase()
        _ -> ""
      end

    ua = if is_binary(user_agent), do: String.downcase(user_agent), else: ""

    cond do
      ch == "macos" -> :macos
      ch == "windows" -> :windows
      ch == "linux" -> :linux
      ch == "ios" -> :ios
      ch == "android" -> :android
      String.contains?(ua, "iphone") or String.contains?(ua, "ipad") -> :ios
      String.contains?(ua, "android") -> :android
      String.contains?(ua, "windows") -> :windows
      String.contains?(ua, "macintosh") or String.contains?(ua, "mac os x") -> :macos
      String.contains?(ua, "linux") or String.contains?(ua, "x11") -> :linux
      true -> nil
    end
  end

  ## Private helpers

  defp auxiliary_filename?(filename) do
    lower = String.downcase(filename)

    MapSet.member?(@auxiliary_exact_names, lower) or
      Enum.any?(@auxiliary_suffixes, &String.ends_with?(lower, &1))
  end

  defp split_extension(filename) do
    lower = String.downcase(filename)

    case Enum.find(@compound_extensions, fn {suffix, _ext, _fmt, _plat} ->
           String.ends_with?(lower, suffix)
         end) do
      {suffix, ext, fmt_spec, ext_platform} ->
        stem_len = byte_size(filename) - byte_size(suffix)
        stem = binary_part(filename, 0, stem_len)
        format = resolve_format(fmt_spec, stem)
        {stem, ext, format, ext_platform}

      nil ->
        raw_ext = Path.extname(filename)

        if raw_ext == "" do
          {filename, nil, nil, nil}
        else
          stem_len = byte_size(filename) - byte_size(raw_ext)
          stem = binary_part(filename, 0, stem_len)
          clean_ext = raw_ext |> String.trim_leading(".") |> String.downcase()
          {stem, clean_ext, String.upcase(clean_ext), nil}
        end
    end
  end

  defp resolve_format(:exe, stem) do
    lower = String.downcase(stem)

    cond do
      Regex.match?(~r/(?:^|[-_.\s])portable(?=$|[-_.\s])/i, lower) ->
        "Portable EXE"

      Regex.match?(~r/(?:^|[-_.\s])(?:setup|installer|install)(?=$|[-_.\s])/i, lower) ->
        "Installer (EXE)"

      true ->
        "EXE"
    end
  end

  defp resolve_format(label, _stem), do: label

  defp detect_arch(stem) do
    Enum.find_value(@arch_patterns, fn {arch, regex} ->
      if Regex.match?(regex, stem), do: arch
    end)
  end

  defp detect_platform(stem) do
    Enum.find_value(@platform_patterns, fn {platform, regex} ->
      if Regex.match?(regex, stem), do: platform
    end)
  end

  defp extract_version_info(stem) do
    masked =
      Regex.replace(@os_sdk_version_mask_regex, stem, fn full ->
        String.duplicate("_", String.length(full))
      end)

    case Regex.run(@version_regex, masked, return: :index) do
      [{full_start, full_len}, {core_start, core_len} | rest_indices] ->
        core_str = binary_part(stem, core_start, core_len)
        version_core = core_str |> String.split(".") |> Enum.map(&String.to_integer/1)

        prerelease =
          case rest_indices do
            [{pre_start, pre_len}] when pre_len > 0 ->
              binary_part(stem, pre_start, pre_len)

            _ ->
              nil
          end

        version =
          if prerelease do
            "#{core_str}-#{prerelease}"
          else
            core_str
          end

        after_pos = full_start + full_len
        remainder = binary_part(stem, after_pos, byte_size(stem) - after_pos)

        build = extract_build_number(stem, remainder, version_core, prerelease)
        channel = determine_channel(prerelease, stem)

        %{
          version: version,
          version_core: version_core,
          prerelease: prerelease,
          build: build,
          channel: channel
        }

      nil ->
        build = extract_build_number(stem, "", nil, nil)
        channel = determine_channel(nil, stem)

        %{
          version: nil,
          version_core: nil,
          prerelease: nil,
          build: build,
          channel: channel
        }
    end
  end

  defp extract_build_number(stem, remainder, version_core, prerelease) do
    cond do
      match = Regex.run(~r/^\+(?:build\.?)?([0-9A-Za-z.]+)/i, remainder) ->
        Enum.at(match, 1)

      match = Regex.run(~r/\(\s*(?:build[\s._-]*)?(\d+)\s*\)/i, stem) ->
        Enum.at(match, 1)

      match = Regex.run(~r/(?:^|[-_.\s])(?:build|bld)[-._]?(\d+)(?=$|[-_.\s()+])/i, stem) ->
        Enum.at(match, 1)

      match = Regex.run(~r/(?:^|[-_.\s])b(\d{1,7})(?=$|[-_.\s()+])/i, stem) ->
        Enum.at(match, 1)

      is_list(version_core) and length(version_core) == 3 and is_nil(prerelease) ->
        case Regex.run(~r/^[-_](\d+)(?=$|[-_.\s()+])/i, remainder) do
          [_, digits] ->
            after_digits =
              binary_part(
                remainder,
                byte_size(digits) + 1,
                byte_size(remainder) - byte_size(digits) - 1
              )

            if Regex.match?(~r/^[-_]?bit\b/i, after_digits), do: nil, else: digits

          _ ->
            nil
        end

      true ->
        nil
    end
  end

  defp determine_channel(prerelease, stem) do
    source = prerelease || extract_channel_token(stem)

    if is_nil(source) do
      :stable
    else
      lower = String.downcase(source)

      cond do
        String.contains?(lower, "nightly") or String.contains?(lower, "canary") -> :nightly
        String.contains?(lower, "alpha") -> :alpha
        String.contains?(lower, "beta") -> :beta
        String.contains?(lower, "rc") -> :rc
        true -> :prerelease
      end
    end
  end

  defp extract_channel_token(stem) do
    case Regex.run(@channel_token_regex, stem) do
      [_, token] -> token
      _ -> nil
    end
  end

  defp compare_version_cores(a, b) do
    max_len = max(length(a), length(b))
    a_pad = a ++ List.duplicate(0, max_len - length(a))
    b_pad = b ++ List.duplicate(0, max_len - length(b))

    Enum.zip(a_pad, b_pad)
    |> Enum.reduce_while(:eq, fn {x, y}, _acc ->
      cond do
        x > y -> {:halt, :gt}
        x < y -> {:halt, :lt}
        true -> {:cont, :eq}
      end
    end)
  end

  defp compare_channels(a, b) do
    ra = Map.get(@channel_stability, a, 5)
    rb = Map.get(@channel_stability, b, 5)

    cond do
      ra > rb -> :gt
      ra < rb -> :lt
      true -> :eq
    end
  end

  defp compare_prereleases(nil, nil), do: :eq
  defp compare_prereleases(nil, _), do: :gt
  defp compare_prereleases(_, nil), do: :lt

  defp compare_prereleases(a, b) do
    a_parts = split_prerelease_parts(a)
    b_parts = split_prerelease_parts(b)
    compare_prerelease_lists(a_parts, b_parts)
  end

  defp split_prerelease_parts(pre) do
    pre
    |> String.split(~r/[.-]/, trim: true)
    |> Enum.flat_map(fn seg ->
      case Regex.run(~r/^([a-zA-Z]+)(\d+)$/, seg) do
        [_, word, num] ->
          [String.downcase(word), String.to_integer(num)]

        _ ->
          case Integer.parse(seg) do
            {n, ""} -> [n]
            _ -> [String.downcase(seg)]
          end
      end
    end)
  end

  defp compare_prerelease_lists([], []), do: :eq
  defp compare_prerelease_lists([], [_ | _]), do: :lt
  defp compare_prerelease_lists([_ | _], []), do: :gt

  defp compare_prerelease_lists([a | rest_a], [b | rest_b]) do
    cmp =
      cond do
        is_integer(a) and is_integer(b) ->
          cond do
            a > b -> :gt
            a < b -> :lt
            true -> :eq
          end

        is_integer(a) and is_binary(b) ->
          :lt

        is_binary(a) and is_integer(b) ->
          :gt

        true ->
          cond do
            a > b -> :gt
            a < b -> :lt
            true -> :eq
          end
      end

    if cmp == :eq, do: compare_prerelease_lists(rest_a, rest_b), else: cmp
  end

  defp compare_builds(nil, nil), do: :eq
  defp compare_builds(b, nil) when is_binary(b), do: :gt
  defp compare_builds(nil, b) when is_binary(b), do: :lt

  defp compare_builds(a, b) do
    case {Integer.parse(a), Integer.parse(b)} do
      {{na, ""}, {nb, ""}} ->
        cond do
          na > nb -> :gt
          na < nb -> :lt
          true -> :eq
        end

      _ ->
        cond do
          a > b -> :gt
          a < b -> :lt
          true -> :eq
        end
    end
  end

  defp compare_timestamps(%DateTime{} = a, %DateTime{} = b), do: DateTime.compare(a, b)
  defp compare_timestamps(%DateTime{}, _), do: :gt
  defp compare_timestamps(_, %DateTime{}), do: :lt
  defp compare_timestamps(_, _), do: :eq
end

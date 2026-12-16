defmodule Clud.Files.PathUtil do
  @moduledoc """
  Safe FTP-style path normalization and splitting for folders and files.
  Rejects traversal attempts, backslashes, control characters, and empty segments.
  """

  @doc """
  Normalizes a file path like `"/foo/bar/report.pdf"` -> `{:ok, %{path: "foo/bar/report.pdf", folder_path: "foo/bar", filename: "report.pdf", segments: ["foo", "bar"]}}`.
  """
  def parse_file_path(raw_path) when is_binary(raw_path) do
    with {:ok, segments} <- split_safe_segments(raw_path),
         true <- segments != [] do
      {folder_segments, [filename]} = Enum.split(segments, -1)

      {:ok,
       %{
         path: Enum.join(segments, "/"),
         folder_path: if(folder_segments == [], do: nil, else: Enum.join(folder_segments, "/")),
         folder_segments: folder_segments,
         filename: filename
       }}
    else
      _ -> {:error, :invalid_path}
    end
  end

  def parse_file_path(_), do: {:error, :invalid_path}

  @doc """
  Normalizes a folder path like `"/foo/bar/"` -> `{:ok, %{path: "foo/bar", segments: ["foo", "bar"]}}` (or `nil` for root).
  """
  def parse_folder_path(nil), do: {:ok, %{path: nil, segments: []}}
  def parse_folder_path(""), do: {:ok, %{path: nil, segments: []}}

  def parse_folder_path(raw_path) when is_binary(raw_path) do
    trimmed = raw_path |> String.trim() |> String.trim("/")

    if trimmed == "" do
      {:ok, %{path: nil, segments: []}}
    else
      with {:ok, segments} <- split_safe_segments(trimmed) do
        {:ok, %{path: Enum.join(segments, "/"), segments: segments}}
      end
    end
  end

  def parse_folder_path(_), do: {:error, :invalid_path}

  defp split_safe_segments(raw) do
    if String.contains?(raw, ["\\", "\0"]) or Regex.match?(~r/[\x00-\x1F\x7F]/, raw) do
      {:error, :invalid_path}
    else
      segments =
        raw
        |> String.trim()
        |> String.trim("/")
        |> String.split("/", trim: true)

      cond do
        Enum.any?(segments, &(&1 in ["", ".", ".."])) ->
          {:error, :invalid_path}

        Enum.any?(segments, &(String.length(&1) > 200)) ->
          {:error, :invalid_path}

        length(segments) > 20 ->
          {:error, :invalid_path}

        true ->
          {:ok, segments}
      end
    end
  end

  @doc """
  Parses TTL values such as `3600`, `"3600"`, `"30m"`, `"24h"`, `"7d"`, `"2w"`, `"never"`, or `nil`.
  Returns `{:ok, integer_seconds | nil}` or `{:error, :invalid_ttl}`.
  """
  def parse_ttl(nil), do: {:ok, nil}
  def parse_ttl(""), do: {:ok, nil}
  def parse_ttl("never"), do: {:ok, nil}
  def parse_ttl("none"), do: {:ok, nil}
  def parse_ttl(sec) when is_integer(sec) and sec > 0, do: {:ok, sec}
  def parse_ttl(sec) when is_integer(sec) and sec <= 0, do: {:error, :invalid_ttl}

  def parse_ttl(raw) when is_binary(raw) do
    trimmed = raw |> String.trim() |> String.downcase()

    cond do
      trimmed in ["", "never", "none", "0"] ->
        {:ok, nil}

      Regex.match?(~r/^\d+$/, trimmed) ->
        {n, ""} = Integer.parse(trimmed)
        if n > 0, do: {:ok, n}, else: {:error, :invalid_ttl}

      match?([_, _, _], Regex.run(~r/^(\d+)([smhdw])$/, trimmed)) ->
        [_, num_str, unit] = Regex.run(~r/^(\d+)([smhdw])$/, trimmed)
        {n, ""} = Integer.parse(num_str)

        mult =
          case unit do
            "s" -> 1
            "m" -> 60
            "h" -> 3600
            "d" -> 86_400
            "w" -> 604_800
          end

        if n > 0, do: {:ok, n * mult}, else: {:error, :invalid_ttl}

      true ->
        {:error, :invalid_ttl}
    end
  end

  def parse_ttl(_), do: {:error, :invalid_ttl}
end

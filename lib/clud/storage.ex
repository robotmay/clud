defmodule Clud.Storage do
  @moduledoc """
  S3-compatible object storage client for Hetzner Object Storage and local MinIO.
  Handles bucket provisioning, multipart upload lifecycle, direct object transfers,
  streaming SHA-256 verification, and presigned GET/PUT URLs.
  """

  alias Clud.Storage.S3Signer

  @health_cache_key {__MODULE__, :health_cache}
  @health_ttl_ms 30_000

  @doc """
  Returns the runtime storage configuration as a map.
  """
  def config do
    Application.get_env(:clud, :storage, []) |> Map.new()
  end

  @doc """
  Returns true when object storage endpoint, region, bucket, and credentials are configured
  with real values (not blank or placeholder `"CHANGE_ME"`).
  """
  def configured? do
    cfg = config()

    Enum.all?([:endpoint, :region, :bucket, :access_key_id, :secret_access_key], fn key ->
      val = Map.get(cfg, key)
      is_binary(val) and String.trim(val) not in ["", "CHANGE_ME"]
    end)
  end

  @doc """
  Checks S3 bucket reachability, caching the result in `:persistent_term` for 30 seconds.
  Pass `force: true` to bypass the cache.
  """
  def health_check(opts \\ []) do
    force? = Keyword.get(opts, :force, false)
    now_ms = System.monotonic_time(:millisecond)

    if not force? do
      case :persistent_term.get(@health_cache_key, nil) do
        {ts, result} when now_ms - ts < @health_ttl_ms -> result
        _ -> run_and_cache_health(now_ms)
      end
    else
      run_and_cache_health(now_ms)
    end
  end

  defp run_and_cache_health(now_ms) do
    result =
      if configured?() do
        cfg = config()
        url = bucket_url(cfg, cfg.endpoint)

        case signed_request(:head, url, [], "", cfg) do
          {:ok, %{status: status}} when status in [200, 404] ->
            {:ok,
             %{bucket: cfg.bucket, region: cfg.region, endpoint: cfg.endpoint, status: status}}

          {:ok, %{status: status}} ->
            {:error, {:s3_http_status, status}}

          {:error, reason} ->
            {:error, reason}
        end
      else
        :unconfigured
      end

    :persistent_term.put(@health_cache_key, {now_ms, result})
    result
  end

  @doc """
  Builds a domain-namespaced S3 object key.
  """
  def object_key(%{root_prefix: root_prefix}, file_id, filename) do
    safe_name = sanitize_filename(filename)
    "#{root_prefix}/#{file_id}/#{safe_name}"
  end

  @doc """
  Ensures the configured bucket exists, creating it if missing.
  """
  def ensure_bucket! do
    cfg = config()
    url = bucket_url(cfg, cfg.endpoint)

    case signed_request(:head, url, [], "", cfg) do
      {:ok, %{status: 200}} ->
        :ok

      {:ok, %{status: 404}} ->
        case signed_request(:put, url, [], "", cfg) do
          {:ok, %{status: status}} when status in [200, 204, 409] ->
            :ok

          {:ok, %{status: status, body: body}} ->
            raise "Failed to create S3 bucket #{cfg.bucket}: HTTP #{status} #{inspect(body)}"

          {:error, reason} ->
            raise "Failed to create S3 bucket #{cfg.bucket}: #{inspect(reason)}"
        end

      {:ok, %{status: status, body: body}} ->
        raise "Failed to inspect S3 bucket #{cfg.bucket}: HTTP #{status} #{inspect(body)}"

      {:error, reason} ->
        raise "Failed to connect to S3 endpoint #{cfg.endpoint}: #{inspect(reason)}"
    end
  end

  @doc """
  Provisions the configured bucket along with browser CORS rules and a 3-day
  incomplete multipart upload lifecycle policy.
  """
  def provision_bucket! do
    unless configured?() do
      raise "Object storage credentials are not configured"
    end

    ensure_bucket!()
    cfg = config()

    unless Map.get(cfg, :start_local_minio, false) do
      put_bucket_cors!(cfg)
      put_bucket_lifecycle!(cfg)
    end

    :ok
  end

  @doc """
  Starts an S3 multipart upload and returns `{:ok, upload_id}`.
  """
  def initiate_multipart_upload(key, content_type \\ "application/octet-stream") do
    cfg = config()
    url = object_url(cfg, key, cfg.endpoint) <> "?uploads="
    headers = [{"content-type", content_type}]

    case signed_request(:post, url, headers, "", cfg) do
      {:ok, %{status: 200, body: body}} ->
        case Regex.run(~r/<UploadId>([^<]+)<\/UploadId>/, to_string(body)) do
          [_, upload_id] -> {:ok, upload_id}
          nil -> {:error, {:invalid_initiate_response, body}}
        end

      {:ok, %{status: status, body: body}} ->
        {:error, {:s3_error, status, body}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Uploads a single multipart chunk directly from the server and returns `{:ok, etag}`.
  """
  def upload_part(key, upload_id, part_number, body)
      when is_integer(part_number) and part_number >= 1 and is_binary(body) do
    cfg = config()

    url =
      object_url(cfg, key, cfg.endpoint) <>
        "?partNumber=#{part_number}&uploadId=#{URI.encode_www_form(upload_id)}"

    headers = S3Signer.sign_headers(:put, url, [], body, cfg)
    extra_opts = Map.get(cfg, :req_options, [])

    opts =
      Keyword.merge(
        [
          method: :put,
          url: url,
          headers: headers,
          body: body,
          decode_body: false,
          receive_timeout: 120_000,
          connect_options: [timeout: 20_000],
          max_retries: 2
        ],
        extra_opts
      )

    case Req.request(opts) do
      {:ok, %{status: 200, headers: resp_headers}} ->
        etag = extract_etag(resp_headers)
        if etag, do: {:ok, etag}, else: {:error, :missing_etag}

      {:ok, %{status: status, body: resp_body}} ->
        {:error, {:s3_error, status, resp_body}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Returns a presigned `PUT` URL for uploading a single object directly from a client.
  """
  def presign_put_object(key, expires_in \\ 3600) do
    cfg = config()
    public_base = String.trim_trailing(cfg.public_endpoint || cfg.endpoint, "/")
    base_url = object_url(cfg, key, public_base)

    S3Signer.presign_url(:put, base_url, [], expires_in, cfg)
  end

  @doc """
  Returns a presigned `PUT` URL for uploading a single multipart chunk (`1..10_000`).
  """
  def presign_upload_part(key, upload_id, part_number, expires_in \\ 3600)
      when is_integer(part_number) and part_number >= 1 do
    cfg = config()
    public_base = String.trim_trailing(cfg.public_endpoint || cfg.endpoint, "/")
    base_url = object_url(cfg, key, public_base)

    S3Signer.presign_url(
      :put,
      base_url,
      [{"partNumber", Integer.to_string(part_number)}, {"uploadId", upload_id}],
      expires_in,
      cfg
    )
  end

  @doc """
  Finalises an S3 multipart upload given a list of `%{part_number: n, etag: "..."}` parts.
  """
  def complete_multipart_upload(key, upload_id, parts) when is_list(parts) do
    case validate_multipart_parts(parts) do
      {:error, reason} ->
        {:error, reason}

      {:ok, clean_parts} ->
        cfg = config()
        url = object_url(cfg, key, cfg.endpoint) <> "?uploadId=" <> URI.encode_www_form(upload_id)

        parts_xml =
          clean_parts
          |> Enum.sort_by(fn {num, _} -> num end)
          |> Enum.map_join("", fn {num, etag} ->
            "<Part><PartNumber>#{num}</PartNumber><ETag>\"#{escape_xml(etag)}\"</ETag></Part>"
          end)

        body = "<CompleteMultipartUpload>#{parts_xml}</CompleteMultipartUpload>"
        headers = [{"content-type", "application/xml"}]

        case signed_request(:post, url, headers, body, cfg) do
          {:ok, %{status: 200, body: resp_body}} ->
            text = to_string(resp_body)

            if String.contains?(text, "<Error>") do
              {:error, {:s3_complete_error, text}}
            else
              :ok
            end

          {:ok, %{status: status, body: resp_body}} ->
            {:error, {:s3_error, status, resp_body}}

          {:error, reason} ->
            {:error, reason}
        end
    end
  end

  defp validate_multipart_parts([]), do: {:error, :invalid_parts}
  defp validate_multipart_parts(parts) when length(parts) > 10_000, do: {:error, :invalid_parts}

  defp validate_multipart_parts(parts) do
    Enum.reduce_while(parts, {:ok, []}, fn
      part, {:ok, acc} when is_map(part) ->
        raw_num = Map.get(part, :part_number, Map.get(part, "part_number"))
        raw_etag = Map.get(part, :etag, Map.get(part, "etag"))

        clean_etag =
          if is_binary(raw_etag),
            do: raw_etag |> String.trim() |> String.trim("\""),
            else: ""

        if is_integer(raw_num) and raw_num in 1..10_000 and
             Regex.match?(~r/^[A-Za-z0-9\-_]{1,128}$/, clean_etag) do
          {:cont, {:ok, [{raw_num, clean_etag} | acc]}}
        else
          {:halt, {:error, :invalid_parts}}
        end

      _, _acc ->
        {:halt, {:error, :invalid_parts}}
    end)
  end

  @doc """
  Aborts an in-progress S3 multipart upload.
  """
  def abort_multipart_upload(key, upload_id) do
    cfg = config()
    url = object_url(cfg, key, cfg.endpoint) <> "?uploadId=" <> URI.encode_www_form(upload_id)

    case signed_request(:delete, url, [], "", cfg) do
      {:ok, %{status: status}} when status in [200, 204, 404] -> :ok
      {:ok, %{status: status, body: body}} -> {:error, {:s3_error, status, body}}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Uploads an in-memory binary to S3.
  """
  def put_object(key, binary, content_type \\ "application/octet-stream")
      when is_binary(binary) do
    cfg = config()
    url = object_url(cfg, key, cfg.endpoint)
    headers = [{"content-type", content_type}]

    case signed_request(:put, url, headers, binary, cfg) do
      {:ok, %{status: status}} when status in [200, 201, 204] -> :ok
      {:ok, %{status: status, body: body}} -> {:error, {:s3_error, status, body}}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Streams an S3 object and computes its SHA-256 hex digest and total byte size in constant memory.
  """
  def stream_sha256(key) do
    cfg = config()
    url = object_url(cfg, key, cfg.endpoint)
    headers = S3Signer.sign_headers(:get, url, [], "", cfg)
    extra_opts = Map.get(cfg, :req_options, [])

    into_fun = fn {:data, chunk}, {req, resp} ->
      if resp.status == 200 do
        state = Req.Response.get_private(resp, :sha_state, :crypto.hash_init(:sha256))
        bytes = Req.Response.get_private(resp, :sha_bytes, 0)

        resp =
          resp
          |> Req.Response.put_private(:sha_state, :crypto.hash_update(state, chunk))
          |> Req.Response.put_private(:sha_bytes, bytes + byte_size(chunk))

        {:cont, {req, resp}}
      else
        {:halt, {req, resp}}
      end
    end

    opts =
      Keyword.merge(
        [
          method: :get,
          url: url,
          headers: headers,
          into: into_fun,
          decode_body: false,
          receive_timeout: 300_000,
          connect_options: [timeout: 20_000],
          max_retries: 1
        ],
        extra_opts
      )

    case Req.request(opts) do
      {:ok, %Req.Response{status: 200} = resp} ->
        state = Req.Response.get_private(resp, :sha_state, :crypto.hash_init(:sha256))
        bytes = Req.Response.get_private(resp, :sha_bytes, 0)
        digest = state |> :crypto.hash_final() |> Base.encode16(case: :lower)
        {:ok, digest, bytes}

      {:ok, %Req.Response{status: 404}} ->
        {:error, :not_found}

      {:ok, %Req.Response{status: status}} ->
        {:error, {:s3_error, status}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Checks object metadata via HEAD.
  """
  def head_object(key) do
    cfg = config()
    url = object_url(cfg, key, cfg.endpoint)

    case signed_request(:head, url, [], "", cfg) do
      {:ok, %{status: 200, headers: headers}} -> {:ok, headers}
      {:ok, %{status: 404}} -> {:error, :not_found}
      {:ok, %{status: status}} -> {:error, {:s3_error, status}}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Returns `{:ok, content_length}` for an object via S3 HEAD.
  """
  def object_content_length(key) do
    case head_object(key) do
      {:ok, headers} -> {:ok, parse_content_length(headers)}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Deletes an object from S3 (treats 404 as idempotent `:ok`).
  """
  def delete_object(key) do
    cfg = config()
    url = object_url(cfg, key, cfg.endpoint)

    case signed_request(:delete, url, [], "", cfg) do
      {:ok, %{status: status}} when status in [200, 204, 404] -> :ok
      {:ok, %{status: status, body: body}} -> {:error, {:s3_error, status, body}}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Lists all object keys in the configured bucket matching `prefix` using `ListObjectsV2`.
  """
  def list_objects(prefix \\ "") when is_binary(prefix) do
    cfg = config()
    do_list_objects(prefix, nil, [], cfg)
  end

  @safe_inline_mime_types MapSet.new(~w(
    image/png
    image/jpeg
    image/webp
    image/gif
    image/avif
    application/pdf
    text/plain
    video/mp4
    video/webm
    audio/mpeg
    audio/ogg
    audio/wav
  ))

  @doc """
  Generates a short-lived presigned `GET` URL for downloads.
  Supports `:expires_in` (default 300), `:download_filename`, `:content_type`, and `:inline` (boolean).
  Only safe MIME types are permitted to render `inline`; all others force `attachment`.
  """
  def presign_get(key, opts \\ []) do
    cfg = config()
    expires_in = Keyword.get(opts, :expires_in, 300)
    public_base = String.trim_trailing(cfg.public_endpoint || cfg.endpoint, "/")
    base_url = object_url(cfg, key, public_base)

    inline? = Keyword.get(opts, :inline, false)

    content_type =
      opts
      |> Keyword.get(:content_type, "")
      |> to_string()
      |> String.downcase()
      |> String.split(";")
      |> hd()
      |> String.trim()

    allow_inline? = inline? and MapSet.member?(@safe_inline_mime_types, content_type)

    query_params =
      case Keyword.get(opts, :download_filename) do
        nil ->
          []

        filename ->
          safe = sanitize_filename(filename)
          disposition = if allow_inline?, do: "inline", else: "attachment"
          [{"response-content-disposition", ~s(#{disposition}; filename="#{safe}")}]
      end

    S3Signer.presign_url(:get, base_url, query_params, expires_in, cfg)
  end

  defp do_list_objects(prefix, token, acc, cfg) do
    qs =
      if token do
        "continuation-token=#{s3_query_encode(token)}&list-type=2&prefix=#{s3_query_encode(prefix)}"
      else
        "list-type=2&prefix=#{s3_query_encode(prefix)}"
      end

    url = bucket_url(cfg, cfg.endpoint) <> "?" <> qs

    case signed_request(:get, url, [], "", cfg) do
      {:ok, %{status: 200, body: body}} ->
        xml = to_string(body)

        keys =
          ~r/<Contents>.*?<Key>([^<]+)<\/Key>.*?<\/Contents>/s
          |> Regex.scan(xml)
          |> Enum.map(fn [_, key] -> unescape_xml(key) end)

        next_acc = acc ++ keys

        if String.contains?(xml, "<IsTruncated>true</IsTruncated>") do
          case Regex.run(~r/<NextContinuationToken>([^<]+)<\/NextContinuationToken>/, xml) do
            [_, next_token] -> do_list_objects(prefix, unescape_xml(next_token), next_acc, cfg)
            _ -> {:ok, next_acc}
          end
        else
          {:ok, next_acc}
        end

      {:ok, %{status: status, body: body}} ->
        {:error, {:s3_error, status, body}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Syncs bucket CORS rules to match enabled domains when running against remote S3.
  """
  def sync_bucket_cors do
    cfg = config()

    if configured?() and not Map.get(cfg, :start_local_minio, false) do
      try do
        put_bucket_cors!(cfg)
        :ok
      rescue
        _ -> :ok
      end
    else
      :ok
    end
  end

  defp allowed_cors_origins do
    hosts =
      try do
        Clud.Domains.list_enabled_domains()
        |> Enum.map(& &1.host)
      rescue
        _ -> []
      end

    hosts =
      if hosts == [] do
        [
          Application.get_env(:clud, :primary_host) || System.get_env("PHX_HOST") ||
            "localhost"
        ]
      else
        hosts
      end

    hosts
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
    |> Enum.map(fn host ->
      scheme = if host in ["localhost", "127.0.0.1"], do: "http", else: "https"
      "#{scheme}://#{host}"
    end)
  end

  defp put_bucket_cors!(cfg) do
    origin_xml =
      Enum.map_join(allowed_cors_origins(), "\n        ", fn origin ->
        "<AllowedOrigin>#{escape_xml(origin)}</AllowedOrigin>"
      end)

    xml = """
    <?xml version="1.0" encoding="UTF-8"?>
    <CORSConfiguration xmlns="http://s3.amazonaws.com/doc/2006-03-01/">
      <CORSRule>
        #{origin_xml}
        <AllowedMethod>GET</AllowedMethod>
        <AllowedMethod>PUT</AllowedMethod>
        <AllowedMethod>HEAD</AllowedMethod>
        <AllowedHeader>*</AllowedHeader>
        <ExposeHeader>ETag</ExposeHeader>
        <ExposeHeader>Content-Range</ExposeHeader>
        <ExposeHeader>Content-Length</ExposeHeader>
        <ExposeHeader>Accept-Ranges</ExposeHeader>
        <MaxAgeSeconds>3600</MaxAgeSeconds>
      </CORSRule>
    </CORSConfiguration>
    """

    put_bucket_subresource!(cfg, "cors", xml, "CORS")
  end

  defp put_bucket_lifecycle!(cfg) do
    xml = """
    <?xml version="1.0" encoding="UTF-8"?>
    <LifecycleConfiguration xmlns="http://s3.amazonaws.com/doc/2006-03-01/">
      <Rule>
        <ID>abort-incomplete-multipart-uploads</ID>
        <Filter><Prefix></Prefix></Filter>
        <Status>Enabled</Status>
        <AbortIncompleteMultipartUpload>
          <DaysAfterInitiation>3</DaysAfterInitiation>
        </AbortIncompleteMultipartUpload>
      </Rule>
    </LifecycleConfiguration>
    """

    put_bucket_subresource!(cfg, "lifecycle", xml, "lifecycle")
  end

  defp put_bucket_subresource!(cfg, subresource, xml, label) do
    url = bucket_url(cfg, cfg.endpoint) <> "?" <> subresource
    md5_b64 = xml |> then(&:crypto.hash(:md5, &1)) |> Base.encode64()
    headers = [{"content-type", "application/xml"}, {"content-md5", md5_b64}]

    case signed_request(:put, url, headers, xml, cfg) do
      {:ok, %{status: status}} when status in [200, 204] ->
        :ok

      {:ok, %{status: status, body: body}} ->
        raise "Failed to configure S3 #{label} on bucket #{cfg.bucket}: HTTP #{status} #{inspect(body)}"

      {:error, reason} ->
        raise "Failed to configure S3 #{label} on bucket #{cfg.bucket}: #{inspect(reason)}"
    end
  end

  defp signed_request(method, url, extra_headers, body, cfg) do
    headers = S3Signer.sign_headers(method, url, extra_headers, body, cfg)
    extra_opts = Map.get(cfg, :req_options, [])

    base_opts = [
      method: method,
      url: url,
      headers: headers,
      body: body,
      decode_body: false,
      receive_timeout: 20_000,
      connect_options: [timeout: 10_000],
      max_retries: 2
    ]

    Req.request(Keyword.merge(base_opts, extra_opts))
  end

  defp extract_etag(headers) when is_map(headers) do
    Enum.find_value(headers, fn {k, v} ->
      if String.downcase(to_string(k)) == "etag" do
        v |> List.wrap() |> List.first() |> to_string() |> String.trim() |> String.trim("\"")
      end
    end)
  end

  defp extract_etag(headers) when is_list(headers) do
    Enum.find_value(headers, fn {k, v} ->
      if String.downcase(to_string(k)) == "etag" do
        v |> to_string() |> String.trim() |> String.trim("\"")
      end
    end)
  end

  defp parse_content_length(headers) when is_map(headers) do
    Enum.find_value(headers, fn {k, v} ->
      if String.downcase(to_string(k)) == "content-length" do
        parse_non_neg_int(List.wrap(v) |> List.first())
      end
    end)
  end

  defp parse_content_length(headers) when is_list(headers) do
    Enum.find_value(headers, fn {k, v} ->
      if String.downcase(to_string(k)) == "content-length" do
        parse_non_neg_int(v)
      end
    end)
  end

  defp parse_content_length(_), do: nil

  defp parse_non_neg_int(val) when is_integer(val) and val >= 0, do: val

  defp parse_non_neg_int(val) when is_binary(val) do
    case Integer.parse(String.trim(val)) do
      {n, ""} when n >= 0 -> n
      _ -> nil
    end
  end

  defp parse_non_neg_int(_), do: nil

  defp bucket_url(cfg, base_endpoint) do
    endpoint = String.trim_trailing(base_endpoint, "/")
    "#{endpoint}/#{cfg.bucket}"
  end

  defp object_url(cfg, key, base_endpoint) do
    endpoint = String.trim_trailing(base_endpoint, "/")
    encoded_key = key |> String.trim_leading("/") |> encode_key()
    "#{endpoint}/#{cfg.bucket}/#{encoded_key}"
  end

  defp encode_key(key) do
    key
    |> String.split("/")
    |> Enum.map_join("/", fn seg -> URI.encode(seg, &URI.char_unreserved?/1) end)
  end

  def sanitize_filename(name) do
    cleaned =
      name
      |> to_string()
      |> String.replace(~r/[\x00-\x1F\x7F"\\;]/u, "")
      |> String.replace("\\", "/")
      |> Path.basename()
      |> String.replace(~r/[^\w.\-() ]+/, "_")
      |> String.trim_leading(".")
      |> String.trim()
      |> String.slice(0, 180)

    if cleaned in ["", ".", ".."], do: "file", else: cleaned
  end

  defp s3_query_encode(str) do
    URI.encode(to_string(str), &URI.char_unreserved?/1)
  end

  defp unescape_xml(str) do
    Regex.replace(~r/&(quot|apos|lt|gt|amp|#[0-9]+|#x[0-9a-fA-F]+);/, str, fn _, entity ->
      case entity do
        "quot" -> "\""
        "apos" -> "'"
        "lt" -> "<"
        "gt" -> ">"
        "amp" -> "&"
        "#x" <> hex -> <<String.to_integer(hex, 16)::utf8>>
        "#" <> dec -> <<String.to_integer(dec)::utf8>>
      end
    end)
  end

  defp escape_xml(str) do
    str
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
  end
end

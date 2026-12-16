defmodule Clud.StorageTest do
  use ExUnit.Case, async: false

  alias Clud.Storage

  test "configured? detects real vs placeholder credentials" do
    assert Storage.configured?()

    orig = Application.get_env(:clud, :storage)

    try do
      Application.put_env(:clud, :storage, Keyword.put(orig, :access_key_id, "CHANGE_ME"))
      refute Storage.configured?()
    after
      Application.put_env(:clud, :storage, orig)
    end
  end

  test "put_object, stream_sha256, head, presign_get, and delete_object against MinIO" do
    payload = "hello-clud-storage-" <> :crypto.strong_rand_bytes(1024)
    expected_sha = :crypto.hash(:sha256, payload) |> Base.encode16(case: :lower)
    key = "test-suite/#{System.unique_integer([:positive])}/sample.bin"

    assert :ok = Storage.put_object(key, payload, "application/octet-stream")
    assert {:ok, size} = Storage.object_content_length(key)
    assert size == byte_size(payload)

    assert {:ok, ^expected_sha, actual_size} = Storage.stream_sha256(key)
    assert actual_size == byte_size(payload)

    presigned_url = Storage.presign_get(key, expires_in: 60, download_filename: "sample.bin")
    assert {:ok, %{status: 200, body: ^payload}} = Req.get(presigned_url, decode_body: false)

    assert :ok = Storage.delete_object(key)
    assert {:error, :not_found} = Storage.head_object(key)
  end

  test "multipart upload and presigned part upload against MinIO" do
    # S3 requires non-final parts >= 5 MiB (5_242_880 bytes)
    part1 = :crypto.strong_rand_bytes(5 * 1024 * 1024 + 128)
    part2 = :crypto.strong_rand_bytes(4096)
    full = part1 <> part2
    expected_sha = :crypto.hash(:sha256, full) |> Base.encode16(case: :lower)
    key = "test-suite/#{System.unique_integer([:positive])}/multipart.bin"

    assert {:ok, upload_id} = Storage.initiate_multipart_upload(key, "application/octet-stream")
    assert {:ok, etag1} = Storage.upload_part(key, upload_id, 1, part1)

    p2_url = Storage.presign_upload_part(key, upload_id, 2, 300)
    {:ok, %{status: 200, headers: hdrs}} = Req.put(p2_url, body: part2, decode_body: false)
    etag2 = hdrs |> Map.get("etag") |> List.first()

    assert :ok =
             Storage.complete_multipart_upload(key, upload_id, [
               %{part_number: 1, etag: etag1},
               %{part_number: 2, etag: etag2}
             ])

    assert {:ok, ^expected_sha, actual_size} = Storage.stream_sha256(key)
    assert actual_size == byte_size(full)

    assert :ok = Storage.delete_object(key)
  end
end

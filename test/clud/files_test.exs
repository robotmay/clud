defmodule Clud.FilesTest do
  use Clud.DataCase, async: false
  use Oban.Testing, repo: Clud.Repo

  alias Clud.{Accounts, Domains, Files, Repo, Storage}
  alias Clud.Files.StoredFile
  alias Clud.Workers.{ExpirySweepWorker, VerifyHashWorker}

  setup do
    {:ok, user} =
      Accounts.register_user(%{email: "files@example.com", password: "super-secret-password"})

    {:ok, domain} =
      Domains.create_domain(%{
        host: "files.example.com",
        root_prefix: "files-example-com",
        is_primary: true
      })

    %{user: user, domain: domain}
  end

  test "folder hierarchy creation, path traversal rejection, and multi-domain isolation", %{
    domain: domain_a
  } do
    {:ok, domain_b} =
      Domains.create_domain(%{host: "cdn.example.com", root_prefix: "cdn-example-com"})

    assert {:error, :invalid_path} =
             Files.init_upload(domain_a, %{
               path: "../../etc/passwd",
               size_bytes: 5,
               sha256: String.duplicate("a", 64)
             })

    assert {:error, :invalid_path} = Files.create_folder(domain_a, "../bad")

    data_a = "domain-a-payload"
    sha_a = :crypto.hash(:sha256, data_a) |> Base.encode16(case: :lower)

    {:ok, init_a} =
      Files.init_upload(domain_a, %{
        path: "team/2026/q4/notes.txt",
        size_bytes: byte_size(data_a),
        sha256: sha_a
      })

    {:ok, %{status: 200}} = Req.put(init_a.put_url, body: data_a, decode_body: false)
    {:ok, %{file: file_a}} = Files.complete_upload(init_a.upload_id)

    assert file_a.path == "team/2026/q4/notes.txt"
    assert file_a.sha256_verified == true
    assert String.starts_with?(file_a.s3_key, "files-example-com/")

    assert {:ok, %{folders: [team_folder], files: []}} = Files.list_folder_contents(domain_a, nil)
    assert team_folder.name == "team"
    assert {:ok, %{folders: [], files: []}} = Files.list_folder_contents(domain_b, nil)

    Storage.delete_object(file_a.s3_key)
  end

  test "rejects upload on SHA-256 mismatch and deletes S3 object", %{domain: domain} do
    data = "actual-content"
    wrong_sha = String.duplicate("0", 64)

    {:ok, init} =
      Files.init_upload(domain, %{
        path: "bad/corrupt.txt",
        size_bytes: byte_size(data),
        sha256: wrong_sha
      })

    {:ok, %{status: 200}} = Req.put(init.put_url, body: data, decode_body: false)
    assert {:error, :hash_mismatch} = Files.complete_upload(init.upload_id)

    file = Repo.get!(StoredFile, init.upload_id)
    assert file.upload_status == "failed"
    assert_enqueued(worker: Clud.Workers.DeleteS3ObjectWorker, args: %{"s3_key" => file.s3_key})
  end

  test "VerifyHashWorker verifies async large files and deletes corrupt ones", %{domain: domain} do
    orig_sync_max = Application.get_env(:clud, :sync_verify_max_bytes)

    try do
      Application.put_env(:clud, :sync_verify_max_bytes, 10)

      good_data = "0123456789abcdef"
      good_sha = :crypto.hash(:sha256, good_data) |> Base.encode16(case: :lower)

      {:ok, init1} =
        Files.init_upload(domain, %{
          path: "async/good.bin",
          size_bytes: byte_size(good_data),
          sha256: good_sha
        })

      {:ok, %{status: 200}} = Req.put(init1.put_url, body: good_data, decode_body: false)
      {:ok, %{file: f1}} = Files.complete_upload(init1.upload_id)
      refute f1.sha256_verified
      assert_enqueued(worker: VerifyHashWorker, args: %{"stored_file_id" => f1.id})

      assert :ok = perform_job(VerifyHashWorker, %{"stored_file_id" => f1.id})
      assert Repo.get!(StoredFile, f1.id).sha256_verified == true
      Storage.delete_object(f1.s3_key)

      # Now corrupt S3 payload
      {:ok, init2} =
        Files.init_upload(domain, %{
          path: "async/bad.bin",
          size_bytes: byte_size(good_data),
          sha256: good_sha
        })

      {:ok, %{status: 200}} = Req.put(init2.put_url, body: "corrupted1234567", decode_body: false)
      {:ok, %{file: f2}} = Files.complete_upload(init2.upload_id)

      assert :ok = perform_job(VerifyHashWorker, %{"stored_file_id" => f2.id})
      assert Repo.get!(StoredFile, f2.id).upload_status == "failed"
      assert {:error, :not_found} = Storage.head_object(f2.s3_key)
    after
      Application.put_env(:clud, :sync_verify_max_bytes, orig_sync_max)
    end
  end

  test "share link max_downloads, password protection, and ExpirySweepWorker", %{domain: domain} do
    data = "secret-artifact"
    sha = :crypto.hash(:sha256, data) |> Base.encode16(case: :lower)

    {:ok, init} =
      Files.init_upload(domain, %{
        path: "releases/app.zip",
        size_bytes: byte_size(data),
        sha256: sha,
        max_downloads: 1,
        password: "secret"
      })

    {:ok, %{status: 200}} = Req.put(init.put_url, body: data, decode_body: false)
    {:ok, %{file: file, share_link: link}} = Files.complete_upload(init.upload_id)

    assert {:error, :password_required, _} = Files.resolve_share_download(link.token)

    assert {:error, :invalid_password, _} =
             Files.resolve_share_download(link.token, password: "wrong")

    assert {:ok, url, _} = Files.resolve_share_download(link.token, password: "secret")
    assert {:ok, %{status: 200, body: ^data}} = Req.get(url, decode_body: false)

    # Single-use link exhausted
    assert {:error, :limit_reached} = Files.resolve_share_download(link.token, password: "secret")

    # Expire file and run sweep
    past = DateTime.add(DateTime.utc_now(), -60, :second) |> DateTime.truncate(:second)
    from(f in StoredFile, where: f.id == ^file.id) |> Repo.update_all(set: [expires_at: past])

    assert :ok = perform_job(ExpirySweepWorker, %{})
    assert Repo.get!(StoredFile, file.id).upload_status == "expired"
    assert {:error, :not_found} = Storage.head_object(file.s3_key)
  end
end

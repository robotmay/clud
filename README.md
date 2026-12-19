<div align="center">

# Clud

**A self-hosted, multi-domain file sharing server backed by S3 and PostgreSQL.**

[![Licence: MIT](https://img.shields.io/badge/Licence-MIT-22272e.svg)](LICENSE)
[![Docker Hub](https://img.shields.io/badge/Docker%20Hub-robotmay%2Fclud-0db7ed.svg)](https://hub.docker.com/r/robotmay/clud)

</div>

Clud (from the Welsh *cludo*, meaning to carry) is an Elixir and Phoenix 1.8 server for hosting and sharing files under your own domains. Metadata, folders, links, and tokens live in PostgreSQL; the files themselves sit in any S3-compatible bucket and upload or download straight between your browser or CLI and object storage.

## What it actually does

Most self-hosted file servers either proxy every byte through your app container or lock you into one hostname. Clud keeps the app server light and lets you run several domains from one instance:

- **Multi-domain namespaces:** Point as many hostnames as you like at the same server. Each domain gets its own S3 root prefix (`<root_prefix>/`), its own folder tree, and isolated share links so a token created on one domain will not resolve on another. Adding or updating a domain automatically syncs your bucket's S3 CORS rules.
- **Large files without buffering:** Files up to 5 TiB go straight to S3 via single or multipart presigned URLs, both from the LiveView browser UI (using streaming Web Crypto / incremental SHA-256) and from the CLI. If you would rather push a file in one request from `curl` or CI, `PUT /api/v1/files/*path` streams chunks straight through to S3 without buffering the request body in memory.
- **SHA-256 verification on every upload:** Uploads up to 64 MiB (`CLUD_SYNC_VERIFY_MAX_BYTES`) are verified synchronously against their declared SHA-256 hash when they finish. Larger files are checked in the background by an Oban worker and stay at HTTP `503` until verification passes.
- **Revocable links and optional public paths:** Share links (`/d/<token>/<filename>`) support expiry timers, download caps, and bcrypt-hashed passwords (checked via `POST`, with `Referrer-Policy: no-referrer`, `Cache-Control: no-store`, and rate-limited unlock attempts). Potentially active types such as HTML and SVG are forced to `Content-Disposition: attachment` rather than rendered inline. Individual files or whole folders can also be marked public to serve straight from `https://<domain>/<folder>/<file>`.
- **Scoped API tokens and a single-file CLI:** Admin sign-in uses standard email/password sessions (no magic links). For scripts, CI builds, or coding agents, you can issue Bearer tokens scoped to a specific domain, folder prefix, permission set, and expiry, and use the zero-dependency Python 3 CLI served directly from `/cli/clud-upload`.
- **Live dashboard and automatic cleanup:** `/admin` shows storage health, bandwidth, and recent downloads over Phoenix PubSub, whilst an Oban job sweeps expired files and orphaned multipart uploads every five minutes.

## Self-Hosting Quick Start

Prebuilt multi-arch Docker images (`linux/amd64` and `linux/arm64`) live on Docker Hub at [`robotmay/clud`](https://hub.docker.com/r/robotmay/clud). The image runs `Clud.Release.migrate` on startup, listens on port `4000`, and exposes a healthcheck at `/health`.

1. Copy `.env.example` to `.env` and generate a secret key:

   ```bash
   cp .env.example .env
   openssl rand -hex 64  # use this for SECRET_KEY_BASE
   ```

2. Fill in `POSTGRES_PASSWORD`, `PHX_HOST`, `SECRET_KEY_BASE`, and your `S3_*` settings (plus `BOOTSTRAP_ADMIN_EMAIL` and `BOOTSTRAP_ADMIN_PASSWORD` if you want the first admin account created on boot), then bring everything up:

   ```bash
   docker compose up -d
   ```

   If you already run PostgreSQL separately, you can pull `robotmay/clud:latest` directly or build from the included `Dockerfile`.

   | Variable | Required | Notes |
   |---|---|---|
   | `DATABASE_URL` | Yes | PostgreSQL connection URL (`ecto://user:pass@host/db`) |
   | `SECRET_KEY_BASE` | Yes | 64-byte hex secret from `mix phx.gen.secret` or `openssl rand -hex 64` |
   | `PHX_HOST` | Yes | Primary public hostname (for example `files.example.com`) |
   | `S3_ENDPOINT` | Yes | S3 endpoint URL (for example `https://s3.us-east-1.amazonaws.com` or your S3 provider's endpoint) |
   | `S3_BUCKET` | Yes | Target S3 bucket name |
   | `S3_ACCESS_KEY_ID` | Yes | S3 access key ID |
   | `S3_SECRET_ACCESS_KEY` | Yes | S3 secret access key |
   | `S3_REGION` | No | S3 region (defaults to `us-east-1`) |
   | `S3_PUBLIC_ENDPOINT` | No | Public S3 endpoint for browser presigned URLs if different from `S3_ENDPOINT` |
   | `BOOTSTRAP_ADMIN_EMAIL` | No | Initial admin email created on first boot when no users exist |
   | `BOOTSTRAP_ADMIN_PASSWORD` | No | Initial admin password paired with `BOOTSTRAP_ADMIN_EMAIL` |
   | `PORT` | No | HTTP port to listen on (defaults to `4000`) |
   | `POOL_SIZE` | No | Ecto database pool size (defaults to `15`) |
   | `CLUD_SYNC_VERIFY_MAX_BYTES` | No | Max file size in bytes verified synchronously on completion (defaults to `67108864` / 64 MiB) |
   | `DNS_CLUSTER_QUERY` | No | Optional `DNSCluster` query for multi-node Erlang clustering |
   | `RESET_ADMIN_EMAIL` / `RESET_ADMIN_PASSWORD` | No | Optional one-off pair evaluated on startup to reset an admin password and revoke old sessions |

3. Stick a HTTPS reverse proxy (Caddy, Nginx, Traefik, or Coolify) in front of port `4000` and make sure it overwrites `X-Real-IP` with the client address so login and link-unlock rate limiting see real IPs.

4. If you did not set `BOOTSTRAP_ADMIN_EMAIL` and `BOOTSTRAP_ADMIN_PASSWORD`, you can create or reset an admin user from inside the container at any time:

   ```bash
   /app/bin/clud eval 'Clud.Release.create_user("you@example.com", "your-password")'
   /app/bin/clud eval 'Clud.Release.reset_password("you@example.com", "new-password")'
   ```

## CLI and API Usage

Every Clud server hosts the Python 3 CLI at `/cli/clud-upload` so you can install it straight from your own domain without cloning the repository:

```bash
curl -fsSL https://files.example.com/cli/clud-upload -o ~/.local/bin/clud-upload && chmod +x ~/.local/bin/clud-upload
clud-upload auth clud_... --url https://files.example.com

# Credentials live in ~/.config/clud/config.json (mode 0600)
clud-upload ./build.tar.gz releases/build.tar.gz --expires 7d
clud-upload ls releases
clud-upload link releases/build.tar.gz --max-downloads 3 --expires 24h
clud-upload rm releases/build.tar.gz

# Configure a folder download page in App Builds mode and create a folder share link
clud-upload folder set releases --page --app-builds --title "My App" --create
clud-upload folder show releases
clud-upload folder link releases --label "Beta testers" --expires 7d
```

If you prefer plain `curl`, you can stream an upload directly in one call with SHA-256 verification:

```bash
SHA=$(sha256sum ./build.tar.gz | awk '{print $1}')
curl -fsSL -X PUT "https://files.example.com/api/v1/files/releases/build.tar.gz" \
  -H "Authorization: Bearer clud_..." \
  -H "X-Content-SHA256: $SHA" \
  -H "X-Clud-Expires-In: 7d" \
  --upload-file ./build.tar.gz
```

## Repository Layout and Development

| Path | Contents |
|---|---|
| `lib/clud/` | Domain namespaces, file metadata, accounts, S3 v4 signer and storage client, Oban workers |
| `lib/clud_web/` | LiveView admin UI, REST API v1, download controller, domain resolver, and rate limiter |
| `assets/` | Tailwind CSS and client-side streaming SHA-256 / multipart S3 uploader |
| `bin/clud-upload` | Zero-dependency Python 3 CLI (copied to `priv/static/cli/clud-upload` for serving) |
| `priv/repo/` | PostgreSQL migrations and local development seed script |
| `scripts/` | Multi-arch Docker build and release script ([`release-docker.sh`](scripts/release-docker.sh)) |

Local development needs Elixir 1.19+, PostgreSQL, and MinIO (`brew install minio/stable/minio`):

```bash
mix setup
mix phx.server
```

The dev server listens on `http://localhost:4000`, starts a local MinIO instance automatically on `127.0.0.1:9020`, and seeds a dev login (`admin@example.com` / `clud-dev-password`). Run the full precommit check before opening a pull request:

```bash
mix precommit

# Publish multi-arch Docker Hub image (amd64 + arm64)
./scripts/release-docker.sh <version>
```

## Contributing and Licence

Issues and pull requests are welcome. If you change `bin/clud-upload`, keep `priv/static/cli/clud-upload` in sync so the copy served by the server matches.

Clud is licensed under the MIT Licence - see [LICENSE](LICENSE).

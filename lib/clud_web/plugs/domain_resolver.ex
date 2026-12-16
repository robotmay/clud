defmodule CludWeb.Plugs.DomainResolver do
  @moduledoc """
  Resolves the incoming `Host` header (or `X-Clud-Domain` override on API routes)
  to a configured `Clud.Domains.Domain` namespace.
  """

  import Plug.Conn
  alias Clud.Domains
  alias Clud.Domains.Cache

  def init(opts), do: opts

  def call(conn, _opts) do
    domain =
      Domains.resolve_domain(conn.host) ||
        Domains.get_primary_domain()

    assign(conn, :current_domain, domain)
  end

  @doc """
  Dynamic `check_origin` callback for `CludWeb.Endpoint` supporting all configured domains.
  """
  def allowed_origin?(%URI{host: host}) when is_binary(host) do
    clean = Domains.normalize_host(host)

    primary =
      Domains.normalize_host(Application.get_env(:clud, :primary_host, "localhost"))

    dev_localhost? =
      Application.get_env(:clud, :dev_routes, false) and clean in ["localhost", "127.0.0.1"]

    clean == primary or
      dev_localhost? or
      Cache.lookup(clean) != nil
  end

  def allowed_origin?(_), do: false
end

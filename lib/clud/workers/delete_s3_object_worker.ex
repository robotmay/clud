defmodule Clud.Workers.DeleteS3ObjectWorker do
  @moduledoc """
  Reliably deletes an S3 object in the background with Oban retries.
  """

  use Oban.Worker, queue: :cleanup, max_attempts: 10

  alias Clud.Storage

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"s3_key" => s3_key}}) do
    if Storage.configured?() do
      case Storage.delete_object(s3_key) do
        :ok -> :ok
        {:error, reason} -> {:error, reason}
      end
    else
      :ok
    end
  end
end

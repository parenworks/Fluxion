require Logger
Logger.configure(level: :warning)

Application.put_env(:compare, Board.Endpoint,
  adapter: Bandit.PhoenixAdapter,
  url: [host: "127.0.0.1", port: 24002],
  http: [ip: {127, 0, 0, 1}, port: 24002],
  server: true,
  secret_key_base: Base.encode64(:crypto.strong_rand_bytes(64)),
  live_view: [signing_salt: "board-live"],
  pubsub_server: Board.PubSub
)

defmodule Board.Store do
  use GenServer
  alias Exqlite.Sqlite3, as: DB
  @tasks String.to_integer(System.get_env("FX_TASKS", "12"))
  true = @tasks in [12, 100, 1000]
  def tasks, do: @tasks

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  def init(_) do
    {:ok, db} = DB.open("/tmp/tasks.db")
    :ok = DB.execute(db, String.replace(File.read!("board.sql"), ":task_count", to_string(@tasks)))
    {:ok, update} = DB.prepare(db, "UPDATE tasks SET edits = edits + 1 WHERE id = ?")
    {:ok, select} = DB.prepare(db, "SELECT edits FROM tasks ORDER BY id")
    {:ok, %{db: db, update: update, select: select}}
  end

  defp snapshot(state) do
    :ok = DB.bind(state.select, [])
    {:ok, rows} = DB.fetch_all(state.db, state.select)
    List.flatten(rows)
  end

  def handle_call(:read, _, state), do: {:reply, snapshot(state), state}

  def handle_call({:toggle, id}, _, state) when id in 1..@tasks do
    :ok = DB.bind(state.update, [id])
    :done = DB.step(state.db, state.update)
    Phoenix.PubSub.broadcast(Board.PubSub, "tasks", {:board, snapshot(state)})
    {:reply, :ok, state}
  end
end

defmodule Board.Live do
  use Phoenix.LiveView

  def mount(_, _, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Board.PubSub, "tasks")
    {:ok, assign(socket, :edits, GenServer.call(Board.Store, :read))}
  end

  def handle_event("toggle", %{"id" => id}, socket) do
    :ok = GenServer.call(Board.Store, {:toggle, String.to_integer(id)})
    {:noreply, socket}
  end

  def handle_info({:board, edits}, socket), do: {:noreply, assign(socket, :edits, edits)}

  def render(assigns) do
    ~H"""
    <button :for={id <- 1..Board.Store.tasks()} phx-click="toggle" phx-value-id={id}>Toggle {id}</button>
    <section id="board">
      <output>Revision {Enum.sum(@edits)}: {Enum.count(@edits, &(rem(&1, 2) == 0))} open</output>
      <ol><li :for={{n, id} <- Enum.with_index(@edits, 1)}>Task {id}: {if rem(n, 2) == 1, do: "done", else: "open"}</li></ol>
    </section>
    """
  end
end

defmodule Board.Layout do
  use Phoenix.Component

  def root(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html>
      <head>
        <title>Tasks</title>
        <meta name="csrf-token" content={Plug.CSRFProtection.get_csrf_token()} />
        <script src="/js/phoenix.min.js"></script>
        <script src="/js/phoenix_live_view.min.js"></script>
      </head>
      <body>
        {@inner_content}
        <script>
          const token = document.querySelector('meta[name="csrf-token"]').content
          new LiveView.LiveSocket("/live", Phoenix.Socket, {params: {_csrf_token: token}}).connect()
        </script>
      </body>
    </html>
    """
  end
end

defmodule Board.Router do
  use Phoenix.Router
  import Phoenix.LiveView.Router

  pipeline :browser do
    plug(:fetch_session)
    plug(:protect_from_forgery)
    plug(:put_root_layout, html: {Board.Layout, :root})
  end

  scope "/" do
    pipe_through(:browser)
    live("/", Board.Live)
  end
end

defmodule Board.Endpoint do
  use Phoenix.Endpoint, otp_app: :compare
  @session [store: :cookie, key: "_board", signing_salt: "board-session", same_site: "Lax"]
  socket("/live", Phoenix.LiveView.Socket, websocket: [connect_info: [session: @session]])
  plug(Plug.Static, at: "/js", from: :phoenix, only: ["phoenix.min.js"])
  plug(Plug.Static, at: "/js", from: :phoenix_live_view, only: ["phoenix_live_view.min.js"])
  plug(Plug.Session, @session)
  plug(Board.Router)
end

children = [{Phoenix.PubSub, name: Board.PubSub}, Board.Store, Board.Endpoint]
{:ok, _} = Supervisor.start_link(children, strategy: :one_for_one)
IO.puts("READY #{System.pid()} #{System.version()}/OTP-#{System.otp_release()}")
Process.sleep(:infinity)

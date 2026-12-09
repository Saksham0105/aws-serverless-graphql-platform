import { useCallback, useEffect, useState, type FormEvent } from "react";
import {
  api,
  applyEvent,
  AuthError,
  subscribeToTasks,
  type Health,
  type SocketStatus,
  type Task,
  type TaskEvent,
} from "./api";
import { authConfigured, completeSignIn, currentUser, signIn, signOut, type User } from "./auth";

const WS_URL = import.meta.env.VITE_WS_URL as string | undefined;

interface FeedItem {
  key: number;
  text: string;
  at: string;
}

/** Auth gate: finishes the Cognito redirect, then shows either the sign-in screen or the board. */
export function App() {
  const [user, setUser] = useState<User | null>(null);
  const [ready, setReady] = useState(false);
  const [authError, setAuthError] = useState<string | null>(null);

  useEffect(() => {
    completeSignIn().then((err) => {
      setAuthError(err);
      setUser(currentUser());
      setReady(true);
    });
  }, []);

  if (!ready) return <div className="shell"><p className="meta">Loading…</p></div>;
  if (!user) return <SignInScreen error={authError} />;
  return <TaskBoard user={user} />;
}

function SignInScreen({ error }: { error: string | null }) {
  return (
    <div className="shell">
      <section className="card signin">
        <p className="eyebrow">React · CloudFront · Lambda · Fargate · RDS</p>
        <h1>Serverless GraphQL task board</h1>
        <p className="meta">
          Sign in with Amazon Cognito to manage your own tasks. Every user sees only their data, and changes
          sync live across your open windows.
        </p>
        {error && <p className="error">{error}</p>}
        {authConfigured ? (
          <div className="signin-actions">
            <button onClick={() => signIn("login")}>Sign in</button>
            <button className="ghost" onClick={() => signIn("signup")}>
              Create account
            </button>
          </div>
        ) : (
          <p className="error">Cognito is not configured (VITE_COGNITO_DOMAIN / VITE_COGNITO_CLIENT_ID).</p>
        )}
      </section>
    </div>
  );
}

function TaskBoard({ user }: { user: User }) {
  const [tasks, setTasks] = useState<Task[]>([]);
  const [health, setHealth] = useState<Health | null>(null);
  const [healthError, setHealthError] = useState(false);
  const [socket, setSocket] = useState<SocketStatus>("offline");
  const [feed, setFeed] = useState<FeedItem[]>([]);
  const [title, setTitle] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const refreshHealth = useCallback(() => {
    api
      .health()
      .then((h) => (setHealth(h), setHealthError(false)))
      .catch(() => setHealthError(true));
  }, []);

  useEffect(() => {
    api
      .tasks()
      .then(setTasks)
      .catch((e: Error) => (e instanceof AuthError ? signOut() : setError(e.message)));
    refreshHealth();
  }, [refreshHealth]);

  useEffect(() => {
    if (!WS_URL) return;
    return subscribeToTasks(
      WS_URL,
      (event: TaskEvent) => {
        setTasks((prev) => applyEvent(prev, event));
        setFeed((prev) =>
          [
            {
              key: Date.now() + Math.random(),
              text: `${event.type.toLowerCase()} · ${event.task.title}`,
              at: new Date().toLocaleTimeString(),
            },
            ...prev,
          ].slice(0, 8),
        );
      },
      setSocket,
    );
  }, []);

  const run = async (fn: () => Promise<Task>, event: TaskEvent["type"]) => {
    setError(null);
    try {
      const task = await fn();
      setTasks((prev) => applyEvent(prev, { type: event, task }));
    } catch (e) {
      if (e instanceof AuthError) return signOut();
      setError((e as Error).message);
    }
  };

  const onSubmit = async (e: FormEvent) => {
    e.preventDefault();
    if (!title.trim()) return;
    setBusy(true);
    await run(() => api.createTask(title), "CREATED");
    setTitle("");
    setBusy(false);
  };

  const done = tasks.filter((t) => t.done).length;

  return (
    <div className="shell">
      <header className="top">
        <div>
          <p className="eyebrow">React · CloudFront · Lambda · Fargate · RDS</p>
          <h1>Serverless GraphQL task board</h1>
        </div>
        <div className="account">
          <span className={`live live--${socket}`}>
            <span className="dot" />
            {socket === "live" ? "Live updates" : socket === "connecting" ? "Connecting" : "Offline"}
          </span>
          <span className="user" title={user.sub}>
            {user.email}
          </span>
          <button className="ghost" onClick={signOut}>
            Sign out
          </button>
        </div>
      </header>

      <section className="health" aria-label="System health">
        <HealthPill label="API · Lambda" value={healthError ? "unreachable" : health?.lambda} />
        <HealthPill label="RDS via Proxy" value={healthError ? "unknown" : health?.database} />
        {health?.readReplica && health.readReplica !== "disabled" && (
          <HealthPill label="RDS read replica" value={healthError ? "unknown" : health.readReplica} />
        )}
        <HealthPill
          label="Private GraphQL (Fargate)"
          value={healthError ? "unknown" : health?.graphqlServer}
          detail={health?.graphqlServerVersion ? `v ${health.graphqlServerVersion.slice(0, 7)}` : undefined}
        />
        <HealthPill label="Subscriptions" value={socket === "live" ? "ok" : socket} />
        <button className="ghost" onClick={refreshHealth}>
          Re-check
        </button>
      </section>

      <main className="grid">
        <section className="card">
          <form className="add" onSubmit={onSubmit}>
            <input
              value={title}
              onChange={(e) => setTitle(e.target.value)}
              placeholder="Add a task…"
              maxLength={200}
              aria-label="Task title"
            />
            <button type="submit" disabled={busy || !title.trim()}>
              {busy ? "Adding…" : "Add"}
            </button>
          </form>

          {error && <p className="error">{error}</p>}

          <p className="meta">
            {tasks.length} tasks · {done} done
          </p>

          <ul className="tasks">
            {tasks.map((t) => (
              <li key={t.id} className={t.done ? "is-done" : undefined}>
                <label>
                  <input type="checkbox" checked={t.done} onChange={() => run(() => api.toggleTask(t.id), "UPDATED")} />
                  <span>{t.title}</span>
                </label>
                <button className="ghost danger" onClick={() => run(() => api.deleteTask(t.id), "DELETED")}>
                  Delete
                </button>
              </li>
            ))}
            {tasks.length === 0 && <li className="empty">No tasks yet. Add one above.</li>}
          </ul>
        </section>

        <aside className="card feed">
          <h2>Subscription feed</h2>
          <p className="meta">Open this page in two windows: changes arrive here over WebSocket.</p>
          <ul>
            {feed.map((f) => (
              <li key={f.key}>
                <time>{f.at}</time>
                {f.text}
              </li>
            ))}
            {feed.length === 0 && <li className="empty">Waiting for events…</li>}
          </ul>
        </aside>
      </main>

      <footer className="foot">Region {health?.region ?? "…"}</footer>
    </div>
  );
}

function HealthPill({ label, value, detail }: { label: string; value?: string; detail?: string }) {
  const state = value === "ok" || value === "live" ? "ok" : value === undefined || value === "connecting" ? "pending" : "bad";
  return (
    <div className={`pill pill--${state}`}>
      <span className="dot" />
      <span className="pill-label">{label}</span>
      <span className="pill-value">{value ?? "…"}</span>
      {detail && <span className="pill-detail">{detail}</span>}
    </div>
  );
}

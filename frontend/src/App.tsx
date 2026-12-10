import { useCallback, useEffect, useState, type FormEvent, type ReactNode } from "react";
import {
  api,
  apiRejectsAnonymous,
  applyEvent,
  AuthError,
  subscribeToTasks,
  type Health,
  type SocketStatus,
  type Task,
  type TaskEvent,
} from "./api";
import { authConfigured, completeSignIn, currentUser, signIn, signOut, type User } from "./auth";
import { Requirements } from "./Requirements";

const WS_URL = import.meta.env.VITE_WS_URL as string | undefined;
// Set at build time from SSM (cloudfront | amplify), so the UI names the CDN that actually serves it.
const CDN = (import.meta.env.VITE_FRONTEND_HOSTING as string | undefined) === "amplify" ? "Amplify" : "CloudFront";
const STACK = ["React", CDN, "API Gateway", "Lambda", "Fargate", "RDS"];

type Filter = "all" | "open" | "done";

interface FeedItem {
  key: number;
  type: TaskEvent["type"];
  title: string;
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

  if (!ready)
    return (
      <div className="center">
        <span className="spinner" aria-label="Loading" />
      </div>
    );
  if (!user) return <SignInScreen error={authError} />;
  return <TaskBoard user={user} />;
}

function Logo() {
  return (
    <span className="logo" aria-hidden="true">
      <svg viewBox="0 0 24 24" width="20" height="20">
        <path
          d="M12 2 21 7v10l-9 5-9-5V7l9-5Zm0 4.2L6.8 9.1v5.8L12 17.8l5.2-2.9V9.1L12 6.2Z"
          fill="currentColor"
        />
      </svg>
    </span>
  );
}

function StackBadges() {
  return (
    <div className="stack">
      {STACK.map((s) => (
        <span key={s} className="chip">
          {s}
        </span>
      ))}
    </div>
  );
}

function SignInScreen({ error }: { error: string | null }) {
  const features: [string, string][] = [
    ["Secure sign-in", "Amazon Cognito with OAuth2 PKCE; the API checks your JWT on every request"],
    ["Private data", "Each user sees only their own tasks, enforced in the database queries"],
    ["Live sync", "Changes reach every open window over a WebSocket subscription"],
  ];
  return (
    <div className="signin-page">
      <section className="signin card">
        <div className="brand">
          <Logo />
          <span>Bitcot · Serverless GraphQL</span>
        </div>
        <h1>Task board on a serverless GraphQL stack</h1>
        <StackBadges />
        <ul className="features">
          {features.map(([title, text]) => (
            <li key={title}>
              <span className="tick" aria-hidden="true">
                ✓
              </span>
              <div>
                <strong>{title}</strong>
                <p>{text}</p>
              </div>
            </li>
          ))}
        </ul>
        {error && <p className="error">{error}</p>}
        {authConfigured ? (
          <div className="signin-actions">
            <button onClick={() => signIn("login")}>Sign in</button>
            <button className="secondary" onClick={() => signIn("signup")}>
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
  const [loaded, setLoaded] = useState(false);
  const [health, setHealth] = useState<Health | null>(null);
  const [healthError, setHealthError] = useState(false);
  const [checking, setChecking] = useState(false);
  const [anonymousBlocked, setAnonymousBlocked] = useState<boolean | null>(null);
  const [socket, setSocket] = useState<SocketStatus>("offline");
  const [feed, setFeed] = useState<FeedItem[]>([]);
  const [title, setTitle] = useState("");
  const [filter, setFilter] = useState<Filter>("all");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const refreshHealth = useCallback(() => {
    setChecking(true);
    apiRejectsAnonymous().then(setAnonymousBlocked);
    api
      .health()
      .then((h) => (setHealth(h), setHealthError(false)))
      .catch(() => setHealthError(true))
      .finally(() => setChecking(false));
  }, []);

  useEffect(() => {
    api
      .tasks()
      .then(setTasks)
      .catch((e: Error) => (e instanceof AuthError ? signOut() : setError(e.message)))
      .finally(() => setLoaded(true));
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
            { key: Date.now() + Math.random(), type: event.type, title: event.task.title, at: new Date().toLocaleTimeString() },
            ...prev,
          ].slice(0, 10),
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
  const open = tasks.length - done;
  const progress = tasks.length ? Math.round((done / tasks.length) * 100) : 0;
  const visible = tasks.filter((t) => (filter === "all" ? true : filter === "done" ? t.done : !t.done));
  const value = (v?: string) => (healthError ? "unreachable" : v);
  const showReplica = !!health?.readReplica && health.readReplica !== "disabled";

  return (
    <div className="app">
      <header className="topbar">
        <div className="brand">
          <Logo />
          <span>Bitcot · Serverless GraphQL</span>
        </div>
        <div className="account">
          <span className={`live live--${socket}`}>
            <span className="dot" />
            {socket === "live" ? "Live" : socket === "connecting" ? "Connecting" : "Offline"}
          </span>
          <span className="avatar" title={user.sub} aria-hidden="true">
            {(user.email ?? "?").charAt(0).toUpperCase()}
          </span>
          <span className="user">{user.email}</span>
          <button className="ghost" onClick={signOut}>
            Sign out
          </button>
        </div>
      </header>

      <div className="shell">
        <section className="hero">
          <div>
            <h1>Task board</h1>
            <p className="sub">GraphQL queries, mutations and live subscriptions on AWS . deployed by Github Actions</p>
          </div>
          <StackBadges />
        </section>

        <section className="stats" aria-label="Task summary">
          <Stat label="Total tasks" value={tasks.length} />
          <Stat label="Open" value={open} />
          <Stat label="Completed" value={done} />
          <div className="stat card">
            <span className="stat-label">Progress</span>
            <span className="stat-value">{progress}%</span>
            <span className="bar">
              <span className={`bar-fill w-${Math.round(progress / 5) * 5}`} />
            </span>
          </div>
        </section>

        <main className="grid">
          <section className="card tasks-card">
            <div className="card-head">
              <h2>My tasks</h2>
              <div className="tabs" role="tablist" aria-label="Filter tasks">
                {(["all", "open", "done"] as Filter[]).map((f) => (
                  <button
                    key={f}
                    role="tab"
                    aria-selected={filter === f}
                    className={`tab ${filter === f ? "tab--on" : ""}`}
                    onClick={() => setFilter(f)}
                  >
                    {f === "all" ? `All ${tasks.length}` : f === "open" ? `Open ${open}` : `Done ${done}`}
                  </button>
                ))}
              </div>
            </div>

            <form className="add" onSubmit={onSubmit}>
              <input
                value={title}
                onChange={(e) => setTitle(e.target.value)}
                placeholder="What needs to be done?"
                maxLength={200}
                aria-label="Task title"
              />
              <button type="submit" disabled={busy || !title.trim()}>
                {busy ? "Adding…" : "Add task"}
              </button>
            </form>

            {error && <p className="error">{error}</p>}

            <ul className="tasks">
              {visible.map((t) => (
                <li key={t.id} className={t.done ? "is-done" : undefined}>
                  <label>
                    <input
                      type="checkbox"
                      checked={t.done}
                      onChange={() => run(() => api.toggleTask(t.id), "UPDATED")}
                    />
                    <span className="check" aria-hidden="true" />
                    <span className="task-title">{t.title}</span>
                  </label>
                  <span className="task-meta">{relativeTime(t.createdAt)}</span>
                  <button
                    className="icon danger"
                    aria-label={`Delete ${t.title}`}
                    title="Delete"
                    onClick={() => run(() => api.deleteTask(t.id), "DELETED")}
                  >
                    <svg viewBox="0 0 24 24" width="16" height="16" aria-hidden="true">
                      <path
                        d="M9 3h6l1 2h4v2H4V5h4l1-2Zm-3 6h12l-1 12H7L6 9Zm4 2v8h2v-8h-2Zm4 0v8h2v-8h-2Z"
                        fill="currentColor"
                      />
                    </svg>
                  </button>
                </li>
              ))}
              {loaded && visible.length === 0 && (
                <li className="empty">
                  {tasks.length === 0 ? "No tasks yet. Add your first one above." : `No ${filter} tasks.`}
                </li>
              )}
              {!loaded && (
                <li className="empty">
                  <span className="spinner" aria-label="Loading tasks" />
                </li>
              )}
            </ul>
          </section>

          <div className="side">
            <section className="card">
              <div className="card-head">
                <h2>System status</h2>
                <button className="ghost" onClick={refreshHealth} disabled={checking}>
                  {checking ? "Checking…" : "Re-check"}
                </button>
              </div>
              <ul className="status">
                <StatusRow name="API" path="API Gateway → Lambda" value={value(health?.lambda)} />
                <StatusRow name="Database" path="Lambda → RDS Proxy → RDS" value={value(health?.database)} />
                {showReplica && (
                  <StatusRow name="Read replica" path="Lambda → RDS replica (reads)" value={value(health?.readReplica)} />
                )}
                <StatusRow
                  name="GraphQL server"
                  path="Lambda → internal ALB → Fargate"
                  value={value(health?.graphqlServer)}
                  detail={health?.graphqlServerVersion ? health.graphqlServerVersion.slice(0, 7) : undefined}
                />
                <StatusRow
                  name="Subscriptions"
                  path="WebSocket API → DynamoDB"
                  value={socket === "live" ? "ok" : socket}
                />
              </ul>
            </section>

            <section className="card feed">
              <div className="card-head">
                <h2>Live events</h2>
                <span className="hint">via WebSocket</span>
              </div>
              <p className="meta">Open this page in a second window: changes made there appear here instantly.</p>
              <ul>
                {feed.map((f) => (
                  <li key={f.key}>
                    <span className={`event event--${f.type.toLowerCase()}`}>{f.type.toLowerCase()}</span>
                    <span className="event-title">{f.title}</span>
                    <time>{f.at}</time>
                  </li>
                ))}
                {feed.length === 0 && <li className="empty">Waiting for events…</li>}
              </ul>
            </section>
          </div>
        </main>

        <Requirements
          cdn={CDN}
          signedIn
          health={healthError ? null : health}
          socket={socket}
          anonymousBlocked={anonymousBlocked}
        />

        <footer className="foot">
          <div className="flow" aria-label="Request path">
            {["Browser", CDN, "API Gateway", "Lambda", "Fargate", "RDS Proxy", "PostgreSQL"].map((s, i) => (
              <Flow key={s} first={i === 0}>
                {s}
              </Flow>
            ))}
          </div>
          <span>Region {health?.region ?? "…"}</span>
        </footer>
      </div>
    </div>
  );
}

function Flow({ children, first }: { children: ReactNode; first: boolean }) {
  return (
    <>
      {!first && <span className="arrow">→</span>}
      <span className="flow-step">{children}</span>
    </>
  );
}

function Stat({ label, value }: { label: string; value: number }) {
  return (
    <div className="stat card">
      <span className="stat-label">{label}</span>
      <span className="stat-value">{value}</span>
    </div>
  );
}

function StatusRow({ name, path, value, detail }: { name: string; path: string; value?: string; detail?: string }) {
  const state = value === "ok" || value === "live" ? "ok" : value === undefined || value === "connecting" ? "pending" : "bad";
  return (
    <li className={`status-row status--${state}`}>
      <span className="dot" />
      <div className="status-text">
        <strong>{name}</strong>
        <span>{path}</span>
      </div>
      {detail && <code className="version">{detail}</code>}
      <span className="badge">{value ?? "…"}</span>
    </li>
  );
}

function relativeTime(iso: string): string {
  const t = Date.parse(iso);
  if (Number.isNaN(t)) return "";
  const s = Math.max(0, Math.round((Date.now() - t) / 1000));
  if (s < 60) return "just now";
  if (s < 3600) return `${Math.floor(s / 60)}m ago`;
  if (s < 86400) return `${Math.floor(s / 3600)}h ago`;
  return new Date(t).toLocaleDateString();
}

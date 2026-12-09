import { getAccessToken } from "./auth";

export interface Task {
  id: string;
  title: string;
  done: boolean;
  createdAt: string;
}

export interface Health {
  lambda: string;
  database: string;
  readReplica: string;
  graphqlServer: string;
  graphqlServerVersion: string | null;
  region: string;
}

export interface TaskEvent {
  type: "CREATED" | "UPDATED" | "DELETED";
  task: Task;
}

const TASK_FIELDS = "id title done createdAt";

/** Thrown when the API rejects the token, so the UI can send the user back to sign-in. */
export class AuthError extends Error {}

// Same origin: CloudFront routes /graphql to API Gateway, so no CORS is involved.
async function gql<T>(query: string, variables: Record<string, unknown> = {}): Promise<T> {
  const token = await getAccessToken();
  if (!token) throw new AuthError("Session expired. Please sign in again.");
  const res = await fetch("/graphql", {
    method: "POST",
    headers: { "content-type": "application/json", authorization: `Bearer ${token}` },
    body: JSON.stringify({ query, variables }),
  });
  if (res.status === 401) throw new AuthError("Session expired. Please sign in again.");
  const body = (await res.json().catch(() => ({}))) as { data?: T; errors?: { message: string }[] };
  if (body.errors?.length) throw new Error(body.errors.map((e) => e.message).join("; "));
  if (!res.ok || !body.data) throw new Error(`Request failed (${res.status})`);
  return body.data;
}

export const api = {
  tasks: () => gql<{ tasks: Task[] }>(`{ tasks { ${TASK_FIELDS} } }`).then((d) => d.tasks),
  health: () =>
    gql<{ health: Health }>(
      "{ health { lambda database readReplica graphqlServer graphqlServerVersion region } }",
    ).then((d) => d.health),
  createTask: (title: string) =>
    gql<{ createTask: Task }>(
      `mutation($title: String!) { createTask(title: $title) { ${TASK_FIELDS} } }`,
      { title },
    ).then((d) => d.createTask),
  toggleTask: (id: string) =>
    gql<{ toggleTask: Task }>(`mutation($id: ID!) { toggleTask(id: $id) { ${TASK_FIELDS} } }`, { id }).then(
      (d) => d.toggleTask,
    ),
  deleteTask: (id: string) =>
    gql<{ deleteTask: Task }>(`mutation($id: ID!) { deleteTask(id: $id) { ${TASK_FIELDS} } }`, { id }).then(
      (d) => d.deleteTask,
    ),
};

/**
 * Live access-control check: calls the API without a token and expects the JWT authorizer to
 * reject it (401). Returns false if the request got through, null if it could not be checked.
 */
export async function apiRejectsAnonymous(fetchFn: typeof fetch = fetch): Promise<boolean | null> {
  try {
    const res = await fetchFn("/graphql", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ query: "{ __typename }" }),
    });
    return res.status === 401;
  } catch {
    return null;
  }
}

/** Applies a subscription event to the local list (idempotent, so our own mutations are not applied twice). */
export function applyEvent(tasks: Task[], event: TaskEvent): Task[] {
  const rest = tasks.filter((t) => t.id !== event.task.id);
  if (event.type === "DELETED") return rest;
  return [event.task, ...rest].sort((a, b) => b.createdAt.localeCompare(a.createdAt));
}

export type SocketStatus = "connecting" | "live" | "offline";

/**
 * GraphQL subscription over the API Gateway WebSocket API, with exponential-backoff reconnect.
 * Returns an unsubscribe function.
 */
export function subscribeToTasks(
  url: string,
  onEvent: (e: TaskEvent) => void,
  onStatus: (s: SocketStatus) => void,
): () => void {
  let socket: WebSocket | undefined;
  let attempt = 0;
  let closed = false;
  let timer: ReturnType<typeof setTimeout> | undefined;

  const connect = async () => {
    onStatus("connecting");
    // Browsers cannot send headers on a WebSocket handshake, so the token goes in the query
    // string. The $connect authorizer verifies it. A fresh token is fetched on every reconnect.
    const token = await getAccessToken();
    if (!token || closed) {
      onStatus("offline");
      return;
    }
    socket = new WebSocket(`${url}?token=${encodeURIComponent(token)}`);
    socket.onopen = () => {
      attempt = 0;
      socket!.send(
        JSON.stringify({
          action: "subscribe",
          id: "tasks",
          query: `subscription { taskChanged { type task { ${TASK_FIELDS} } } }`,
        }),
      );
    };
    socket.onmessage = (msg) => {
      const data = JSON.parse(msg.data as string);
      if (data.type === "subscribed") onStatus("live");
      if (data.type === "next" && data.payload?.data?.taskChanged) onEvent(data.payload.data.taskChanged);
    };
    socket.onclose = () => {
      onStatus("offline");
      if (closed) return;
      timer = setTimeout(connect, Math.min(30_000, 1000 * 2 ** attempt++));
    };
  };

  connect();
  return () => {
    closed = true;
    clearTimeout(timer);
    socket?.close();
  };
}

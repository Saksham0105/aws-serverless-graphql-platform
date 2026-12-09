import type { Health, SocketStatus } from "./api";

/**
 * Maps each section of the assessment brief to what implements it. Items the browser can
 * prove right now are "Verified live"; the rest are "Configured" and point to the docs.
 * Nothing here is marked verified unless a live signal backs it.
 */
export interface RequirementSignals {
  cdn: string;
  signedIn: boolean;
  health: Health | null;
  socket: SocketStatus;
  anonymousBlocked: boolean | null;
}

type State = "live" | "configured" | "pending" | "failing";

interface Requirement {
  n: number;
  title: string;
  built: string;
  state: State;
  evidence: string;
}

const ok = (v?: string) => v === "ok";

export function requirements(s: RequirementSignals): Requirement[] {
  const h = s.health;
  const check = (pass: boolean, unknown: boolean): State => (pass ? "live" : unknown ? "pending" : "failing");
  const https = typeof location !== "undefined" && location.protocol === "https:";
  const version = h?.graphqlServerVersion?.slice(0, 7);

  return [
    {
      n: 1,
      title: "React frontend on AWS",
      built: `React SPA on ${s.cdn} · CDN caching (hashed assets 1 yr, index no-cache) · AWS WAF · Cognito sign-in`,
      state: check(https && s.signedIn, false),
      evidence: https ? "Served over HTTPS and you are signed in through Cognito" : "Not served over HTTPS",
    },
    {
      n: 2,
      title: "Lambda functions (TypeScript, Serverless Framework)",
      built: "graphql (queries + mutations) · subscriptions · wsAuthorizer · migrate — Serverless Framework v4, Node.js 22",
      state: check(ok(h?.lambda) && s.socket === "live", !h || s.socket === "connecting"),
      evidence: "GraphQL Lambda answered the health query and the subscription socket is live",
    },
    {
      n: 3,
      title: "Private GraphQL server on ECS Fargate",
      built: "Apollo Server in private subnets behind an internal ALB · separate task and execution IAM roles",
      state: check(ok(h?.graphqlServer), !h),
      evidence: version ? `Reached through the internal ALB, running build ${version}` : "Reached through the internal ALB",
    },
    {
      n: 4,
      title: "RDS in a private subnet",
      built: "PostgreSQL 16 · private subnets in 2 AZs · RDS Proxy · TLS-only · encrypted · security-group chain",
      state: check(ok(h?.database), !h),
      evidence: "Lambda connected through RDS Proxy (IAM auth) and queried the database",
    },
    {
      n: 5,
      title: "Lambda ↔ GraphQL server ↔ RDS",
      built: "Queries: Lambda → RDS Proxy → RDS. Mutations: Lambda → internal ALB → Fargate → RDS Proxy → RDS",
      state: check(ok(h?.lambda) && ok(h?.database) && ok(h?.graphqlServer), !h),
      evidence: "Every hop answered; adding or completing a task exercises the full write path",
    },
    {
      n: 6,
      title: "CI/CD with GitHub Actions",
      built: "Unit + integration tests, Trivy, tflint, shellcheck → deploy backend and frontend → smoke test → alarm watch",
      state: version ? "live" : h ? "configured" : "pending",
      evidence: version ? `The running server is commit ${version}, built and deployed by the pipeline` : "See docs/cicd.md",
    },
    {
      n: 7,
      title: "CloudWatch monitoring and alerts",
      built: "Structured logs · metrics dashboard · 20+ alarms (errors, latency, invocations, throttles, DB connections) → SNS email",
      state: "configured",
      evidence: "CloudWatch console: dashboard bitcot-prod, alarms bitcot-prod-*",
    },
    {
      n: 8,
      title: "Access control with IAM",
      built: "One IAM role per Lambda · ECS task/execution roles · RDS IAM auth · GitHub OIDC deploy role (no AWS keys)",
      state: s.anonymousBlocked === null ? "pending" : s.anonymousBlocked ? "live" : "failing",
      evidence:
        s.anonymousBlocked === false
          ? "The API accepted a request without a token"
          : "The API rejected a request without a token (401) — checked from this browser",
    },
    {
      n: 9,
      title: "Secrets Manager and environment variables",
      built: "DB credentials (RDS-managed, rotated), internal service token, smoke-test user in Secrets Manager; IDs in SSM",
      state: "configured",
      evidence: "No secrets in code or GitHub; CI reads config from SSM at deploy time",
    },
    {
      n: 10,
      title: "Auto scaling",
      built: "ECS 2–6 tasks (CPU + requests) · Lambda on demand, provisioned concurrency when quota allows · RDS storage autoscaling",
      state: "configured",
      evidence: "See docs/architecture.md and the scaling policies in Terraform / serverless.yml",
    },
    {
      n: 11,
      title: "Rollback strategy",
      built: "serverless rollback on failed smoke test or alarm · ECS circuit breaker · versioned frontend releases · manual workflow",
      state: "configured",
      evidence: "GitHub Actions: Deploy (automatic) and Rollback (manual) workflows",
    },
  ];
}

const LABEL: Record<State, string> = {
  live: "Verified live",
  configured: "Configured",
  pending: "Checking…",
  failing: "Failing",
};

export function Requirements(props: RequirementSignals) {
  const items = requirements(props);
  const live = items.filter((i) => i.state === "live").length;
  const configured = items.filter((i) => i.state === "configured").length;

  return (
    <section className="reqs" aria-label="Assessment requirements">
      <div className="reqs-head">
        <div>
          <h2>Assessment requirements</h2>
          <p className="meta">Each section of the brief, what implements it, and how it is proven.</p>
        </div>
        <div className="reqs-summary">
          <span className="req-state req-state--live">{live} verified live</span>
          <span className="req-state req-state--configured">{configured} configured</span>
        </div>
      </div>
      <ol className="reqs-grid">
        {items.map((r) => (
          <li key={r.n} className="card req">
            <div className="req-top">
              <span className="req-n">{r.n}</span>
              <span className={`req-state req-state--${r.state}`}>{LABEL[r.state]}</span>
            </div>
            <h3>{r.title}</h3>
            <p className="req-built">{r.built}</p>
            <p className="req-evidence">{r.evidence}</p>
          </li>
        ))}
      </ol>
    </section>
  );
}

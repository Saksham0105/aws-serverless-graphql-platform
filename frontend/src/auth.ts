/**
 * Cognito sign-in for a SPA: OAuth 2.0 Authorization Code flow with PKCE (RFC 7636).
 *
 *  1. signIn()          -> redirect to the Cognito hosted page with a SHA-256 code challenge
 *  2. Cognito           -> redirects back with ?code=...&state=...
 *  3. completeSignIn()  -> exchanges the code + verifier for tokens (no client secret needed)
 *
 * Tokens are kept in sessionStorage: they are scoped to the tab and cleared when it closes,
 * and the strict CSP (script-src 'self') protects against injected scripts reading them.
 * A new tab signs in with one click, because Cognito's own session cookie skips the password.
 */

const DOMAIN = (import.meta.env.VITE_COGNITO_DOMAIN as string | undefined) ?? "";
const CLIENT_ID = (import.meta.env.VITE_COGNITO_CLIENT_ID as string | undefined) ?? "";
const STORE = "bitcot.auth.tokens";
const PKCE = "bitcot.auth.pkce";

export interface User {
  email: string;
  sub: string;
}

interface Tokens {
  accessToken: string;
  idToken: string;
  refreshToken?: string;
  expiresAt: number; // epoch ms
}

export const authConfigured = Boolean(DOMAIN && CLIENT_ID);
const redirectUri = () => `${window.location.origin}/`;

// ---------------------------------------------------------------- PKCE helpers
export function base64Url(bytes: Uint8Array): string {
  let bin = "";
  bytes.forEach((b) => (bin += String.fromCharCode(b)));
  return btoa(bin).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

export function randomString(byteLength = 48): string {
  return base64Url(crypto.getRandomValues(new Uint8Array(byteLength)));
}

export async function codeChallenge(verifier: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(verifier));
  return base64Url(new Uint8Array(digest));
}

export function decodeJwt(token: string): Record<string, unknown> {
  const payload = token.split(".")[1].replace(/-/g, "+").replace(/_/g, "/");
  const json = decodeURIComponent(
    Array.from(atob(payload), (c) => "%" + c.charCodeAt(0).toString(16).padStart(2, "0")).join(""),
  );
  return JSON.parse(json);
}

// ---------------------------------------------------------------- token storage
const load = (): Tokens | null => {
  const raw = sessionStorage.getItem(STORE);
  return raw ? (JSON.parse(raw) as Tokens) : null;
};
const save = (t: Tokens) => sessionStorage.setItem(STORE, JSON.stringify(t));

async function tokenRequest(body: Record<string, string>): Promise<Tokens> {
  const res = await fetch(`${DOMAIN}/oauth2/token`, {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({ client_id: CLIENT_ID, ...body }),
  });
  if (!res.ok) throw new Error(`Token request failed (${res.status})`);
  const t = (await res.json()) as {
    access_token: string;
    id_token: string;
    refresh_token?: string;
    expires_in: number;
  };
  return {
    accessToken: t.access_token,
    idToken: t.id_token,
    refreshToken: t.refresh_token ?? body.refresh_token,
    expiresAt: Date.now() + t.expires_in * 1000,
  };
}

// ---------------------------------------------------------------- public API
export async function signIn(mode: "login" | "signup" = "login"): Promise<void> {
  const verifier = randomString();
  const state = randomString(16);
  sessionStorage.setItem(PKCE, JSON.stringify({ verifier, state }));

  const params = new URLSearchParams({
    response_type: "code",
    client_id: CLIENT_ID,
    redirect_uri: redirectUri(),
    scope: "openid email",
    state,
    code_challenge_method: "S256",
    code_challenge: await codeChallenge(verifier),
  });
  window.location.assign(`${DOMAIN}/${mode}?${params}`);
}

/** Handles the redirect back from Cognito. Returns an error message, if any. */
export async function completeSignIn(): Promise<string | null> {
  const params = new URLSearchParams(window.location.search);
  const code = params.get("code");
  const error = params.get("error_description") ?? params.get("error");
  if (!code && !error) return null;

  window.history.replaceState(null, "", "/"); // drop ?code from the address bar and history
  if (error) return error;

  const pkce = JSON.parse(sessionStorage.getItem(PKCE) ?? "null") as { verifier: string; state: string } | null;
  sessionStorage.removeItem(PKCE);
  if (!pkce || pkce.state !== params.get("state")) return "Sign-in state mismatch. Please try again."; // CSRF guard

  try {
    save(
      await tokenRequest({
        grant_type: "authorization_code",
        code: code!,
        redirect_uri: redirectUri(),
        code_verifier: pkce.verifier,
      }),
    );
    return null;
  } catch (e) {
    return (e as Error).message;
  }
}

/** Returns a valid access token, refreshing it silently when it is about to expire. */
export async function getAccessToken(): Promise<string | null> {
  const t = load();
  if (!t) return null;
  if (t.expiresAt - 60_000 > Date.now()) return t.accessToken;
  if (!t.refreshToken) return null;
  try {
    const fresh = await tokenRequest({ grant_type: "refresh_token", refresh_token: t.refreshToken });
    save(fresh);
    return fresh.accessToken;
  } catch {
    sessionStorage.removeItem(STORE);
    return null;
  }
}

export function currentUser(): User | null {
  const t = load();
  if (!t) return null;
  const claims = decodeJwt(t.idToken);
  return { email: String(claims.email ?? ""), sub: String(claims.sub ?? "") };
}

export function signOut(): void {
  sessionStorage.removeItem(STORE);
  // Also ends the Cognito hosted-UI session, so the next sign-in asks for the password again.
  const params = new URLSearchParams({ client_id: CLIENT_ID, logout_uri: redirectUri() });
  window.location.assign(`${DOMAIN}/logout?${params}`);
}

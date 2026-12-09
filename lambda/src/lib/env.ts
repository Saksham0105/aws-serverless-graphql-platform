export function env(name: string): string {
  const value = process.env[name];
  if (!value) throw new Error(`Missing required env var ${name}`);
  return value;
}

/** Structured JSON logs make CloudWatch Logs Insights queries trivial. */
export const log = {
  info: (msg: string, extra: Record<string, unknown> = {}) =>
    console.log(JSON.stringify({ level: "info", msg, ...extra })),
  warn: (msg: string, extra: Record<string, unknown> = {}) =>
    console.warn(JSON.stringify({ level: "warn", msg, ...extra })),
  error: (msg: string, extra: Record<string, unknown> = {}) =>
    console.error(JSON.stringify({ level: "error", msg, ...extra })),
};

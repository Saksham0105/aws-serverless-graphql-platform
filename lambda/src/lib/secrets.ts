import { GetSecretValueCommand, SecretsManagerClient } from "@aws-sdk/client-secrets-manager";

const client = new SecretsManagerClient({});
const cache = new Map<string, { value: string; expires: number }>();
const TTL_MS = 5 * 60 * 1000;

/**
 * Secrets are read at runtime (never baked into env vars or the CI pipeline) and
 * cached for 5 minutes per container, so a rotated secret is picked up quickly
 * without calling Secrets Manager on every request.
 */
export async function getSecret(arn: string): Promise<string> {
  const hit = cache.get(arn);
  if (hit && hit.expires > Date.now()) return hit.value;

  const res = await client.send(new GetSecretValueCommand({ SecretId: arn }));
  if (!res.SecretString) throw new Error(`Secret ${arn} has no string value`);
  cache.set(arn, { value: res.SecretString, expires: Date.now() + TTL_MS });
  return res.SecretString;
}

export async function getJsonSecret<T>(arn: string): Promise<T> {
  return JSON.parse(await getSecret(arn)) as T;
}

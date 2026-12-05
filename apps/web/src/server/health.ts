import { getPrisma } from '@studio/db';
import { parseEnv, redisEnvSchema, serviceUrlsEnvSchema } from '@studio/shared';
import { Redis } from 'ioredis';
import { z } from 'zod';

export type CheckStatus = 'ok' | 'down';
export interface CheckResult {
  name: string;
  label: string;
  status: CheckStatus;
  latencyMs: number;
  detail?: string;
}

async function timed(
  name: string,
  label: string,
  fn: () => Promise<string | void>,
): Promise<CheckResult> {
  const start = performance.now();
  try {
    const detail = await fn();
    return {
      name,
      label,
      status: 'ok',
      latencyMs: Math.round(performance.now() - start),
      ...(detail ? { detail } : {}),
    };
  } catch (err) {
    return {
      name,
      label,
      status: 'down',
      latencyMs: Math.round(performance.now() - start),
      detail: err instanceof Error ? err.message.slice(0, 160) : 'erro',
    };
  }
}

async function httpHealth(url: string): Promise<string | void> {
  const res = await fetch(url, { signal: AbortSignal.timeout(2_500), cache: 'no-store' });
  if (!res.ok) throw new Error(`HTTP ${res.status}`);
  const body = (await res.json().catch(() => null)) as {
    version?: string;
    profile?: string;
  } | null;
  return body?.profile ? `perfil ${body.profile}` : undefined;
}

export async function checkDatabase(): Promise<CheckResult> {
  return timed('postgres', 'Banco (Postgres)', async () => {
    await getPrisma().$queryRaw`SELECT 1`;
  });
}

export async function checkRedis(): Promise<CheckResult> {
  return timed('redis', 'Filas (Redis)', async () => {
    const { REDIS_URL } = parseEnv(redisEnvSchema);
    const client = new Redis(REDIS_URL, {
      lazyConnect: true,
      connectTimeout: 2_000,
      maxRetriesPerRequest: 0,
    });
    try {
      await client.connect();
      const pong = await client.ping();
      if (pong !== 'PONG') throw new Error(`resposta inesperada: ${pong}`);
    } finally {
      client.disconnect();
    }
  });
}

/** Checagem completa (tela Saúde). */
export async function checkAll(): Promise<CheckResult[]> {
  const urls = parseEnv(serviceUrlsEnvSchema);
  const checks: Array<Promise<CheckResult>> = [
    checkDatabase(),
    checkRedis(),
    timed('agents', 'Agentes', () => httpHealth(`${urls.AGENTS_URL}/health`)),
    timed('render', 'Render (Remotion)', () => httpHealth(`${urls.RENDER_URL}/health`)),
    timed('worker-media', 'Mídia (FFmpeg/Python)', () => httpHealth(`${urls.MEDIA_URL}/health`)),
  ];
  if (urls.S3_HEALTH_URL) {
    const s3 = urls.S3_HEALTH_URL;
    checks.push(
      timed('s3', 'Armazenamento (S3)', async () => {
        const res = await fetch(s3, { signal: AbortSignal.timeout(2_500), cache: 'no-store' });
        if (res.status >= 500) throw new Error(`HTTP ${res.status}`);
      }),
    );
  }
  return Promise.all(checks);
}

const keyStatusSchema = z.object({
  anthropic: z.boolean(),
  gemini: z.boolean(),
  googleTts: z.boolean(),
  youtube: z.boolean(),
});
export type ApiKeyStatus = z.infer<typeof keyStatusSchema>;

/** As chaves de API, o que cada uma faz e o que acontece sem ela (o painel nunca vê o valor). */
export const API_KEYS: Array<{ id: keyof ApiKeyStatus; label: string; env: string; use: string }> =
  [
    {
      id: 'anthropic',
      label: 'Claude',
      env: 'ANTHROPIC_API_KEY',
      use: 'roteiro, Revisor, triagem da Pauta, Conformidade e Comando',
    },
    {
      id: 'gemini',
      label: 'Imagens (Google)',
      env: 'GEMINI_API_KEY',
      use: 'imagens das cenas e variações na tela Arte',
    },
    {
      id: 'googleTts',
      label: 'Voz do Google',
      env: 'GOOGLE_TTS_API_KEY',
      use: 'voz do Zeca (Chirp 3 HD)',
    },
    {
      id: 'youtube',
      label: 'YouTube Data API',
      env: 'YOUTUBE_API_KEY',
      use: 'pesquisa no YouTube (só metadados) e Caçador de parceiros',
    },
  ];

/** Quais chaves os agentes têm no .env (pelo /health interno); null se os agentes não respondem. */
export async function agentKeyStatus(): Promise<ApiKeyStatus | null> {
  try {
    const urls = parseEnv(serviceUrlsEnvSchema);
    const res = await fetch(`${urls.AGENTS_URL}/health`, {
      signal: AbortSignal.timeout(2_500),
      cache: 'no-store',
    });
    if (!res.ok) return null;
    const body = (await res.json()) as { keys?: unknown };
    const parsed = keyStatusSchema.safeParse(body.keys);
    return parsed.success ? parsed.data : null;
  } catch {
    return null;
  }
}

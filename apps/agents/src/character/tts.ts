import { getAllSettings, type PrismaClient } from '@studio/db';
import { assertWithinBudget } from '@studio/llm';
import {
  CHIRP3_HD_USD_PER_MILLION,
  createTtsProvider,
  ProviderError,
  type TtsProvider,
  type TtsProviderId,
} from '@studio/providers';
import { channelDay, channelMonth } from '@studio/shared';
import { budgetStatus } from '../research/ledger';

/** Para antes do fim da cota grátis (margem para contagens diferentes da do Google). */
export const FREE_TIER_MARGIN = 0.95;

export class TtsQuotaError extends ProviderError {
  override name = 'TtsQuotaError';
}

/** Caracteres de voz do Google já gastos neste mês (cache não conta). */
export async function googleCharsThisMonth(prisma: PrismaClient): Promise<number> {
  const agg = await prisma.costLedger.aggregate({
    _sum: { characters: true },
    where: {
      provider: 'tts',
      model: { startsWith: 'google:' },
      dayKey: { startsWith: channelMonth() },
    },
  });
  return agg._sum.characters ?? 0;
}

/** Quanto custa, de verdade, gastar `chars` agora (só o que passar da cota grátis paga). */
export function paidCostUsd(usedBefore: number, chars: number, freeChars: number): number {
  const paidChars =
    Math.max(0, usedBefore + chars - freeChars) - Math.max(0, usedBefore - freeChars);
  return (paidChars * CHIRP3_HD_USD_PER_MILLION) / 1_000_000;
}

export interface TtsChoiceOptions {
  mediaUrl: string;
  googleApiKey?: string | undefined;
  /** Voz pedida explicitamente (clipe com "Google", `REAL=1`, aceite com a voz de teste). */
  override?: TtsProviderId;
}

/**
 * Escolhe a voz: a pedida no clipe (`override`) ou a de Configurações → Voz do Zeca, também no
 * modo simulado. No modo simulado a voz do Google NUNCA paga (só a cota grátis, mesmo com
 * "permitir pagar" ligado); sem chave ou com a cota grátis no fim, sai a voz de teste e `note`
 * explica por quê (o painel mostra). Fora do modo simulado, falta de chave é erro (a produção
 * para com a mensagem do que configurar).
 */
export async function chooseTts(
  prisma: PrismaClient,
  opts: TtsChoiceOptions,
): Promise<{ tts: TtsProvider; note?: string }> {
  const settings = await getAllSettings(prisma);
  const c = settings.character;
  const simulation = settings['mode.simulation'];
  let id: TtsProviderId = opts.override ?? c.ttsProvider;
  let note: string | undefined;
  if (id === 'google' && simulation && !opts.override) {
    const limit = Math.floor(c.freeCharsPerMonth * FREE_TIER_MARGIN);
    if (!opts.googleApiKey) {
      id = 'fake';
      note =
        'voz de teste: falta a chave da voz do Google (GOOGLE_TTS_API_KEY no .env; rode o windows\\configurar-chaves-radar-neon.bat)';
    } else if ((await googleCharsThisMonth(prisma)) >= limit) {
      id = 'fake';
      note =
        'voz de teste: a cota grátis da voz do Google acabou neste mês (o modo simulado não paga)';
    }
  }
  return { tts: buildTts(prisma, id, opts, settings, simulation), ...(note ? { note } : {}) };
}

/**
 * Voz pedida por uma produção: aceite = voz de teste; `real` (REAL=1) = a de Configurações sem
 * as regras do modo simulado; senão nada (vale `chooseTts`).
 */
export function voiceOverride(
  opts: { real?: boolean | undefined; testVoice?: boolean | undefined },
  configured: TtsProviderId,
): { override?: TtsProviderId } {
  if (opts.testVoice) return { override: 'fake' };
  if (opts.real) return { override: configured };
  return {};
}

/** A voz do clipe (ver `chooseTts`). */
export async function ttsForClip(
  prisma: PrismaClient,
  opts: TtsChoiceOptions,
): Promise<TtsProvider> {
  return (await chooseTts(prisma, opts)).tts;
}

function buildTts(
  prisma: PrismaClient,
  id: TtsProviderId,
  opts: TtsChoiceOptions,
  settings: Awaited<ReturnType<typeof getAllSettings>>,
  simulation: boolean,
): TtsProvider {
  const c = settings.character;
  // No modo simulado nada é pago: a trava para na cota grátis mesmo com "permitir pagar".
  const allowPaid = c.allowPaid && !simulation;
  return createTtsProvider(id, {
    mediaUrl: opts.mediaUrl,
    google: {
      apiKey: opts.googleApiKey,
      voice: c.googleVoice,
      speakingRate: c.speakingRate,
      guard: async (chars) => {
        const used = await googleCharsThisMonth(prisma);
        const limit = Math.floor(c.freeCharsPerMonth * FREE_TIER_MARGIN);
        if (!allowPaid && used + chars > limit) {
          throw new TtsQuotaError(
            `cota grátis da voz do Google quase no fim (${used.toLocaleString('pt-BR')} de ` +
              `${c.freeCharsPerMonth.toLocaleString('pt-BR')} caracteres neste mês). ` +
              (simulation
                ? 'O modo simulado não paga: use a voz de teste ou espere o mês virar.'
                : 'Libere "permitir pagar além da cota" em Configurações ou espere o mês virar.'),
          );
        }
        const cost = paidCostUsd(used, chars, c.freeCharsPerMonth);
        if (cost > 0) {
          // Confere o teto como se este gasto já tivesse acontecido.
          const b = await budgetStatus(prisma);
          assertWithinBudget({
            ...b,
            spentTodayUsd: b.spentTodayUsd + cost,
            spentMonthUsd: b.spentMonthUsd + cost,
          });
        }
      },
    },
  });
}

/** Registra no ledger um trecho de voz gerado (cache não gasta e não entra). */
export async function recordTts(
  prisma: PrismaClient,
  tts: TtsProvider,
  r: { chars: number; cached?: boolean | undefined },
  task: string,
  voiceLabel?: string,
  productionId?: string,
): Promise<number> {
  if (r.cached) return 0;
  let costUsd = 0;
  if (tts.id === 'google') {
    const settings = await getAllSettings(prisma);
    costUsd = paidCostUsd(
      await googleCharsThisMonth(prisma),
      r.chars,
      settings.character.freeCharsPerMonth,
    );
  }
  await prisma.costLedger.create({
    data: {
      dayKey: channelDay(),
      provider: 'tts',
      model: tts.id === 'google' ? `google:${voiceLabel ?? 'voz'}` : tts.id,
      task,
      characters: r.chars,
      costUsd,
      simulated: !tts.real,
      productionId: productionId ?? null,
    },
  });
  return costUsd;
}

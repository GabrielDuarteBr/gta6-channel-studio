import { ProviderError, type TtsProviderId } from '@studio/providers';

/** O .bat que coloca as chaves no .env sem trocar a versão do projeto. */
export const KEYS_BAT = 'windows\\configurar-chaves-radar-neon.bat';

export class MissingKeysError extends ProviderError {
  override name = 'MissingKeysError';
}

export interface KeyCheckInput {
  /** Modo simulado (ou `real` do aceite já aplicado). */
  simulation: boolean;
  /** Voz que a produção vai usar (Configurações, ou a de teste nos aceites). */
  voice: TtsProviderId;
  anthropicApiKey?: string | undefined;
  googleTtsKey?: string | undefined;
  /** Testes injetam o cliente/a voz: aí não há chave a conferir. */
  llmInjected?: boolean;
  ttsInjected?: boolean;
}

/** Chaves que faltam para produzir de verdade (vazio = pode seguir). */
export function missingProductionKeys(input: KeyCheckInput): string[] {
  if (input.simulation) return [];
  const missing: string[] = [];
  if (!input.llmInjected && !input.anthropicApiKey) {
    missing.push('a do Claude (ANTHROPIC_API_KEY), que escreve o roteiro');
  }
  if (!input.ttsInjected && input.voice === 'google' && !input.googleTtsKey) {
    missing.push('a da voz do Google (GOOGLE_TTS_API_KEY)');
  }
  return missing;
}

/**
 * Modo real: confere as chaves ANTES de gastar qualquer coisa. Sem a do Claude o roteiro sairia
 * do modelo de teste sem avisar; sem a da voz do Google (escolhida em Configurações) a produção
 * pararia depois do roteiro já pago. A das imagens não é obrigatória: sem ela as cenas ficam com
 * a Biblioteca ou só com o Zeca (o motivo vai para as notas da arte).
 */
export function assertProductionKeys(input: KeyCheckInput): void {
  const missing = missingProductionKeys(input);
  if (!missing.length) return;
  const voiceTip =
    input.voice === 'google' && !input.googleTtsKey
      ? ' (ou troque a Voz do Zeca para a de teste)'
      : '';
  throw new MissingKeysError(
    `Modo simulado desligado, mas falta no .env ${missing.join(' e ')}. ` +
      `Rode o ${KEYS_BAT} e clique em "Tentar de novo", ou ligue o modo simulado em ` +
      `Configurações${voiceTip}. Nada foi gasto.`,
  );
}

/** Quais chaves de API estão no .env (só sim/não, nunca o valor). Vai no /health interno. */
export interface ApiKeyStatus {
  anthropic: boolean;
  gemini: boolean;
  googleTts: boolean;
  youtube: boolean;
}

export function apiKeyStatus(env: NodeJS.ProcessEnv = process.env): ApiKeyStatus {
  const has = (name: string) => !!env[name]?.trim();
  return {
    anthropic: has('ANTHROPIC_API_KEY'),
    gemini: has('GEMINI_API_KEY'),
    googleTts: has('GOOGLE_TTS_API_KEY'),
    youtube: has('YOUTUBE_API_KEY'),
  };
}

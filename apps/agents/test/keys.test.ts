import { describe, expect, it } from 'vitest';
import {
  apiKeyStatus,
  assertProductionKeys,
  MissingKeysError,
  missingProductionKeys,
} from '../src/production/keys';

describe('chaves para produzir de verdade', () => {
  it('modo simulado não precisa de chave nenhuma', () => {
    expect(missingProductionKeys({ simulation: true, voice: 'google' })).toEqual([]);
  });

  it('modo real: Claude sempre; voz do Google só quando é a escolhida', () => {
    expect(missingProductionKeys({ simulation: false, voice: 'fake' })).toHaveLength(1);
    expect(missingProductionKeys({ simulation: false, voice: 'google' })).toHaveLength(2);
    expect(
      missingProductionKeys({
        simulation: false,
        voice: 'google',
        anthropicApiKey: 'k',
        googleTtsKey: 'k',
      }),
    ).toEqual([]);
    // testes injetam o cliente e a voz
    expect(
      missingProductionKeys({
        simulation: false,
        voice: 'google',
        llmInjected: true,
        ttsInjected: true,
      }),
    ).toEqual([]);
  });

  it('o erro diz o que fazer, não tenta de novo e não cita valores', () => {
    let err: unknown;
    try {
      assertProductionKeys({ simulation: false, voice: 'google', anthropicApiKey: 'segredo-123' });
    } catch (e) {
      err = e;
    }
    expect(err).toBeInstanceOf(MissingKeysError);
    const e = err as MissingKeysError;
    expect(e.retryable).toBe(false);
    expect(e.message).toContain('GOOGLE_TTS_API_KEY');
    expect(e.message).not.toContain('ANTHROPIC_API_KEY');
    expect(e.message).not.toContain('segredo-123');
    expect(e.message).toContain('configurar-chaves-radar-neon.bat');
  });
});

describe('situação das chaves no /health', () => {
  it('só diz sim/não; vazio ou espaços conta como falta', () => {
    const status = apiKeyStatus({
      ANTHROPIC_API_KEY: 'sk-ant-xyz',
      GEMINI_API_KEY: '',
      GOOGLE_TTS_API_KEY: '   ',
    });
    expect(status).toEqual({ anthropic: true, gemini: false, googleTts: false, youtube: false });
    expect(JSON.stringify(status)).not.toContain('sk-ant');
  });
});

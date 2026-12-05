import { describe, expect, it } from 'vitest';
import { canRedo } from '@/server/production';

describe('produzir de novo', () => {
  it('só vídeo pronto e ainda não aprovado para publicar', () => {
    expect(canRedo({ status: 'READY', publication: null })).toBe(true);
    expect(canRedo({ status: 'READY', publication: { status: 'CANCELED' } })).toBe(true);
    expect(canRedo({ status: 'READY', publication: { status: 'FAILED' } })).toBe(true);
    for (const status of ['QUEUED', 'UPLOADING', 'SCHEDULED', 'PUBLISHED', 'MANUAL']) {
      expect(canRedo({ status: 'READY', publication: { status } })).toBe(false);
    }
    expect(canRedo({ status: 'FAILED', publication: null })).toBe(false);
    expect(canRedo({ status: 'RENDERING', publication: null })).toBe(false);
  });
});

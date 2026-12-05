'use client';

import { Clapperboard, RefreshCw } from 'lucide-react';
import { useActionState } from 'react';
import { Button } from '@/components/ui/button';
import { redoProductionAction, startProductionAction, type ProductionActionState } from './actions';

export function ProduceForm({ storyId }: { storyId: string }) {
  const [state, action, pending] = useActionState<ProductionActionState, FormData>(
    startProductionAction,
    {},
  );
  return (
    <form action={action} className="flex flex-wrap items-center gap-2">
      <input type="hidden" name="storyId" value={storyId} />
      <Button type="submit" size="sm" disabled={pending || state.ok}>
        <Clapperboard /> {pending ? 'Enviando…' : 'Produzir'}
      </Button>
      {state.message ? (
        <p role="status" className="text-xs text-palm">
          {state.message}
        </p>
      ) : null}
      {state.error ? (
        <p role="alert" className="text-xs text-alert">
          {state.error}
        </p>
      ) : null}
    </form>
  );
}

/** Refaz um vídeo pronto (ainda não aprovado) com as configurações de agora. */
export function RedoForm({ productionId }: { productionId: string }) {
  const [state, action, pending] = useActionState<ProductionActionState, FormData>(
    redoProductionAction,
    {},
  );
  return (
    <form action={action} className="flex flex-wrap items-center gap-2" data-testid="refazer">
      <input type="hidden" name="productionId" value={productionId} />
      <button
        type="submit"
        disabled={pending || state.ok}
        className="inline-flex items-center gap-1 rounded-full border border-night-600 px-3 py-1 text-xs text-haze-300 hover:bg-night-800 disabled:opacity-50"
        title="Faz um vídeo novo desta história com o modo, a voz e a arte de agora (o antigo é cancelado)"
      >
        <RefreshCw className="size-3" /> {pending ? 'Enviando…' : 'Produzir de novo'}
      </button>
      {state.message ? (
        <p role="status" className="text-xs text-palm">
          {state.message}
        </p>
      ) : null}
      {state.error ? (
        <p role="alert" className="text-xs text-alert">
          {state.error}
        </p>
      ) : null}
    </form>
  );
}

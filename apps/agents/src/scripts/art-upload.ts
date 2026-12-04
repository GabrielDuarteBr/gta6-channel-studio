/**
 * Envia a arte do artista sem passar pelo painel, com as MESMAS conferências do painel
 * (saveArtPack: nomes, tipo pelos bytes, SVG seguro, mesma tela e prova de direitos obrigatória).
 * Usado pelo `make arte` (scripts/arte-upload.sh) e pelo windows/subir-arte-zeca.bat.
 *
 *   tsx src/scripts/art-upload.ts /data/work/<pasta>
 *     a pasta tem as camadas (.png/.svg), o pedido.json {artist, rightsProof, pivots?, activate?}
 *     e, se houver, o contrato em prova.pdf|prova.png|prova.jpg
 *   tsx src/scripts/art-upload.ts --ativar <versão>
 *
 * A arte nasce RASCUNHO; só vira a arte em uso com --ativar (ou "Usar esta arte" no painel).
 * A última linha é um JSON {"resumo": {...}} lido pelo script do Windows.
 */
import { readdir, readFile, stat } from 'node:fs/promises';
import { join, resolve } from 'node:path';
import { z } from 'zod';
import { pivotsSchema, type ArtFileInput } from '@studio/avatar';
import {
  activateArt,
  ArtPackError,
  getPrisma,
  RIGHTS_PROOF_MAX_BYTES,
  rightsProofKind,
  saveArtPack,
} from '@studio/db';
import { parseEnv, s3EnvSchema } from '@studio/shared';
import { S3ObjectStore } from '@studio/storage';

const WORK_ROOT = '/data/work/';
const ACTOR = 'dono (script)';

const requestSchema = z.object({
  artist: z.string(),
  rightsProof: z.string(),
  pivots: pivotsSchema.optional(),
  activate: z.boolean().default(false),
});

const prisma = getPrisma();

async function activate(version: number) {
  const row = await prisma.characterArt.findUnique({ where: { version } });
  if (!row) throw new Error(`a versão ${version} da arte não existe`);
  await activateArt(prisma, version, ACTOR);
  console.log(`Arte v${version} em uso: os próximos vídeos, Shorts e thumbnails saem com ela.`);
}

async function upload(dirArg: string) {
  const dir = resolve(dirArg);
  if (!dir.startsWith(WORK_ROOT)) throw new Error(`a pasta precisa estar em ${WORK_ROOT}`);
  const request = requestSchema.parse(JSON.parse(await readFile(join(dir, 'pedido.json'), 'utf8')));
  const names = (await readdir(dir)).sort();

  let proof: { bytes: Uint8Array; mime: string; ext: string } | null = null;
  const proofName = names.find((n) => /^prova\.(pdf|png|jpe?g)$/i.test(n));
  if (proofName) {
    if ((await stat(join(dir, proofName))).size > RIGHTS_PROOF_MAX_BYTES) {
      throw new ArtPackError('O arquivo do contrato passa de 8 MB.');
    }
    const bytes = new Uint8Array(await readFile(join(dir, proofName)));
    const kind = rightsProofKind(bytes);
    if (!kind) throw new ArtPackError('O contrato precisa ser PDF, PNG ou JPG.');
    proof = { bytes, ...kind };
  }

  const files: ArtFileInput[] = [];
  for (const name of names) {
    if (name === proofName || !/\.(png|svg)$/i.test(name)) continue;
    files.push({ name, bytes: new Uint8Array(await readFile(join(dir, name))) });
  }

  const saved = await saveArtPack(prisma, new S3ObjectStore(parseEnv(s3EnvSchema)), {
    files,
    artist: request.artist,
    rightsProof: request.rightsProof,
    proof,
    ...(request.pivots ? { pivots: request.pivots } : {}),
    actor: ACTOR,
  });
  const row = await prisma.characterArt.findUniqueOrThrow({ where: { version: saved.version } });
  const layers = Object.keys(row.files as Record<string, unknown>).length;
  console.log(
    `Arte v${saved.version} guardada como RASCUNHO: ${layers} camadas, tela ${row.canvasWidth}x${row.canvasHeight}` +
      `${proof ? ', contrato anexado' : ''}.`,
  );
  for (const w of saved.warnings) console.log(`  aviso: ${w}`);
  if (request.activate) await activate(saved.version);
  return {
    versao: saved.version,
    camadas: layers,
    tela: `${row.canvasWidth}x${row.canvasHeight}`,
    avisos: saved.warnings,
    ativada: request.activate,
  };
}

let exitCode = 0;
try {
  const args = process.argv.slice(2);
  if (args[0] === '--ativar') {
    const version = z.coerce.number().int().positive().parse(args[1]);
    await activate(version);
    console.log(JSON.stringify({ resumo: { ok: true, versao: version, ativada: true } }));
  } else {
    const result = await upload(args[0] ?? '');
    console.log(JSON.stringify({ resumo: { ok: true, ...result } }));
  }
} catch (err) {
  exitCode = 1;
  const e = err as Error;
  console.error(`❌ ${e.message}`);
  const details = err instanceof ArtPackError ? err.errors : [];
  for (const d of details) console.error(`   - ${d}`);
  console.log(
    JSON.stringify({ resumo: { ok: false, erro: e.message.slice(0, 300), detalhes: details } }),
  );
} finally {
  await prisma.$disconnect();
}
process.exit(exitCode);

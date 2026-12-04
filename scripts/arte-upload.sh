#!/usr/bin/env bash
# Envia a arte do artista para o estúdio sem abrir o painel (as mesmas conferências do painel).
#   make arte ZIP=~/zeca-arte.zip ARTISTA="Nome do artista" PROVA="Contrato de cessão assinado em ..."
#   opcionais: PROVA_ARQUIVO=~/contrato.pdf  PESCOCO=37,57  OMBRO=80,44  ATIVAR=1
#   em vez de ZIP, PASTA=<pasta com as camadas>
# Sem PESCOCO/OMBRO, usa os pontos de giro do LEIA-ME.txt do pacote (se houver) ou os padrões.
# A arte entra como RASCUNHO (ATIVAR=1 já a coloca em uso). A última linha é o JSON do resumo.
set -euo pipefail
cd "$(dirname "$0")/.."

COMPOSE="${COMPOSE:-docker compose -f infra/docker-compose.yml ${COMPOSE_EXTRA:-} --env-file .env}"
src="${ZIP:-${PASTA:-}}"
fail() {
  echo "❌ $1"
  python3 -c 'import json,sys; print(json.dumps({"resumo": {"ok": False, "erro": sys.argv[1]}}, ensure_ascii=False))' "$1"
  exit 2
}
[ -n "$src" ] || fail "informe ZIP=<arquivo .zip> (ou PASTA=<pasta com as camadas>)"
[ -e "$src" ] || fail "não achei: $src"
[ -n "${ARTISTA:-}" ] || fail "informe ARTISTA=\"nome do artista\""
[ -n "${PROVA:-}" ] || fail "informe PROVA=\"contrato de cessão ou licença: quem cedeu, data e o que o canal pode fazer\""
if [ -n "${PROVA_ARQUIVO:-}" ] && [ ! -f "$PROVA_ARQUIVO" ]; then fail "não achei o contrato: $PROVA_ARQUIVO"; fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -m 755 "$tmp/envio"

# Extrai só as camadas (.png/.svg, sem pastas: só o nome do arquivo), confere tamanhos e monta o pedido.
SRC="$src" OUT="$tmp/envio" python3 -I - <<'PY'
import json, os, re, shutil, sys, zipfile

src, out = os.environ["SRC"], os.environ["OUT"]
MAX_FILE, MAX_TOTAL = 8 * 1024 * 1024, 24 * 1024 * 1024
layers, readme, total = [], "", 0

def stop(msg):
    print(f"❌ {msg}")
    print(json.dumps({"resumo": {"ok": False, "erro": msg}}, ensure_ascii=False))
    sys.exit(3)

def add(base, size, read):
    global total
    if base in layers:
        stop(f"nome repetido no pacote: {base}")
    if size > MAX_FILE:
        stop(f"{base} passa de 8 MB")
    total += size
    if total > MAX_TOTAL:
        stop("o pacote passa de 24 MB (reduza as imagens)")
    with open(os.path.join(out, base), "wb") as f:
        f.write(read())
    layers.append(base)

if zipfile.is_zipfile(src):
    with zipfile.ZipFile(src) as z:
        for i in z.infolist():
            name = i.filename.replace("\\", "/")
            base = os.path.basename(name)
            if i.is_dir() or not base or base.startswith(".") or "__MACOSX/" in name:
                continue
            if base.lower().endswith((".png", ".svg")):
                add(base, i.file_size, lambda i=i: z.read(i))
            elif base.lower() == "leia-me.txt":
                readme = z.read(i).decode("utf-8", "replace")
elif os.path.isdir(src):
    for base in sorted(os.listdir(src)):
        p = os.path.join(src, base)
        if not os.path.isfile(p) or base.startswith("."):
            continue
        if base.lower().endswith((".png", ".svg")):
            add(base, os.path.getsize(p), lambda p=p: open(p, "rb").read())
        elif base.lower() == "leia-me.txt":
            readme = open(p, encoding="utf-8", errors="replace").read()
else:
    stop("o arquivo não é um .zip nem uma pasta")
if not layers:
    stop("nenhuma camada .png ou .svg no pacote")

def pair(env, labels):
    raw = os.environ.get(env, "").strip()
    if raw:
        try:
            parts = [float(x) for x in re.split(r"[,; ]+", raw) if x]
        except ValueError:
            parts = []
        if len(parts) != 2:
            stop(f"{env} precisa de dois números (ex.: {env}=37,57; decimal com ponto)")
        return parts, "informado"
    found = []
    for label in labels:
        m = re.search(label + r"\s*=\s*(\d+(?:[.,]\d+)?)", readme)
        if m:
            found.append(float(m.group(1).replace(",", ".")))
    return (found, "do LEIA-ME.txt") if len(found) == 2 else (None, "padrão")

head, head_src = pair("PESCOCO", [r"Pesco[cç]o X", r"Pesco[cç]o Y"])
arm, arm_src = pair("OMBRO", [r"Ombro X", r"Ombro Y"])
for v in (head or []) + (arm or []):
    if not 0 <= v <= 100:
        stop("pontos de giro vão de 0 a 100 (% da tela)")
request = {
    "artist": os.environ.get("ARTISTA", ""),
    "rightsProof": os.environ.get("PROVA", ""),
    "activate": os.environ.get("ATIVAR", "0") == "1",
}
if head or arm:
    request["pivots"] = {"head": head or [50, 55], "arm": arm or [66, 62]}
with open(os.path.join(out, "pedido.json"), "w", encoding="utf-8") as f:
    json.dump(request, f, ensure_ascii=False)

proof = os.environ.get("PROVA_ARQUIVO", "")
if proof:
    ext = os.path.splitext(proof)[1].lower().lstrip(".")
    if ext not in ("pdf", "png", "jpg", "jpeg"):
        stop("o contrato precisa ser PDF, PNG ou JPG")
    if os.path.getsize(proof) > MAX_FILE:
        stop("o contrato passa de 8 MB")
    shutil.copyfile(proof, os.path.join(out, "prova." + ("jpg" if ext == "jpeg" else ext)))

fmt = lambda p: f"{p[0]:g},{p[1]:g}" if p else "padrão"
print(f"  {len(layers)} camadas no pacote; pontos de giro: pescoço {fmt(head)} ({head_src}), ombro {fmt(arm)} ({arm_src})")
PY

id="arte-envio-$(date +%Y%m%d%H%M%S)-$$"
echo "  Enviando para o estúdio..."
$COMPOSE cp "$tmp/envio" "agents:/data/work/$id" >/dev/null 2>&1 ||
  fail "não consegui copiar o pacote para o estúdio (ele está no ar? rode: make up)"
set +e
$COMPOSE exec -T agents node_modules/.bin/tsx src/scripts/art-upload.ts "/data/work/$id"
code=$?
set -e
# A cópia entra no container como root: quem apaga é o root.
$COMPOSE exec -T -u root agents rm -rf "/data/work/$id" >/dev/null 2>&1 || true
exit "$code"

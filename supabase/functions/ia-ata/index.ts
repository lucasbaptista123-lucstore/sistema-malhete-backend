// Sistema Malhete: ata com inteligência artificial (0163).
// estado: há serviço, a Loja ligou, quantos pedidos restam. previa: o texto exato que sairia, com os nomes em código.
// escrever: confere a marca da prévia, chama o serviço, devolve os nomes e grava a proposta por parte.
// Nada do texto da ata vai para o log nem para ia_uso.
import Anthropic from "npm:@anthropic-ai/sdk@1.25.0";
import { admin, CORS, Falha, resposta, SUPABASE_URL, usuarioDe } from "../_shared/asaas.ts";
import { devolver, FalhaSimulada, FORMATO, INSTRUCAO, lerEscritas, montarPrevia, simular, type Escrita, type Material, type Previa, type Respostas } from "../_shared/ata_ia.ts";

declare const EdgeRuntime: { waitUntil(p: Promise<unknown>): void } | undefined;

const PROJETO_TESTE = "https://heblivnebprikxcjsuan.supabase.co";
const CHAVE = (Deno.env.get("ANTHROPIC_API_KEY") ?? "").trim();
// a simulação só vale no TESTE, mesmo que o segredo seja copiado para outro projeto
const SIMULADA = Deno.env.get("IA_SIMULADA") === "1" && SUPABASE_URL === PROJETO_TESTE;
const MODELO = (Deno.env.get("IA_MODELO") ?? "").trim() || "claude-sonnet-5-6";
const SERVICO = SIMULADA || CHAVE !== "";
const LIMITE_MS = 60_000;
const NAO_RESPONDEU = "O serviço de escrita não respondeu. As suas anotações estão salvas. Quer usar as frases da Loja?";

type Banco = ReturnType<typeof usuarioDe>;
type Resultado = "ok" | "formato" | "tempo" | "recusa" | "servico" | "descartado";
type Uso = { entrada: number | null; saida: number | null };

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const id = (v: unknown, nome: string) => {
  if (typeof v !== "string" || !UUID.test(v)) throw new Falha(`Informe ${nome}.`);
  return v;
};
const espera = (ms: number) => new Promise((r) => setTimeout(r, ms));

/** Recusa do banco (raise exception) é texto para a pessoa; o resto é erro nosso. */
function doBanco(e: { code?: string; message: string }): never {
  if (e.code === "P0001") throw new Falha(e.message, /permiss/i.test(e.message) ? 403 : 400);
  throw new Error(`banco ${e.code ?? "sem código"}`);
}

async function marcar(t: string) {
  const h = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(t));
  return [...new Uint8Array(h)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

function lerRespostas(v: unknown): Respostas {
  const r: Respostas = {};
  if (!v || typeof v !== "object" || Array.isArray(v)) return r;
  for (const [k, x] of Object.entries(v as Record<string, unknown>).slice(0, 200)) {
    const y = x as { acao?: unknown; id?: unknown } | null;
    if (!y || k.length > 200) continue;
    if (y.acao === "codigo" || y.acao === "nao") r[k] = { acao: y.acao };
    else if (y.acao === "irmao" && typeof y.id === "string") r[k] = { acao: "irmao", id: y.id };
  }
  return r;
}

/** Confere quem chama e monta o que sairia. A leitura larga (admin) só acontece depois da conferência. */
async function preparar(banco: Banco, ata: string, respostas: Respostas) {
  if (!SERVICO) throw new Falha("A escrita com inteligência artificial ainda não está disponível.");
  const c = await banco.rpc("ata_ia_conferir", { p_ata: ata });
  if (c.error) doBanco(c.error);
  const { data, error } = await admin.rpc("ata_ia_material", { p_ata: ata });
  if (error) doBanco(error);
  const m = data as Material;
  const ids = new Set(m.pessoas.map((p) => p.id));
  for (const [k, r] of Object.entries(respostas)) if (r.acao === "irmao" && !ids.has(r.id ?? "")) delete respostas[k];
  const pv = montarPrevia(m, respostas);
  return { m, pv, marca: await marcar(pv.texto) };
}

/** Uma chamada ao serviço. Sem repetição automática do SDK, para não cobrar de novo. */
async function chamar(pv: Previa, ate: number, uso: Uso): Promise<Escrita[] | "formato" | "tempo" | "recusa" | "servico"> {
  if (SIMULADA) {
    await espera(1500);
    try { return simular(pv); } catch (e) { if (e instanceof FalhaSimulada) return e.tipo; throw e; }
  }
  const resta = ate - Date.now();
  if (resta < 5_000) return "tempo";
  try {
    const cliente = new Anthropic({ apiKey: CHAVE, maxRetries: 0, timeout: resta });
    const r = await cliente.messages.create({
      model: MODELO,
      max_tokens: 8000,
      system: INSTRUCAO,
      messages: [{ role: "user", content: pv.texto }],
      output_config: { effort: "low", format: { type: "json_schema", schema: FORMATO } },
    }, { signal: AbortSignal.timeout(resta) });
    uso.entrada = (uso.entrada ?? 0) + r.usage.input_tokens;
    uso.saida = (uso.saida ?? 0) + r.usage.output_tokens;
    if (r.stop_reason === "refusal") return "recusa";
    if (r.stop_reason !== "end_turn") return "formato";
    return lerEscritas(r.content.map((b) => (b.type === "text" ? b.text : "")).join("")) ?? "formato";
  } catch (e) {
    // só o tipo e o código: a mensagem do serviço pode repetir o que foi enviado
    console.error("ia-ata serviço", e instanceof Anthropic.APIError ? `${e.name} ${e.status ?? ""}` : e instanceof Error ? e.name : "erro");
    return Date.now() >= ate - 500 ? "tempo" : "servico";
  }
}

async function trabalhar(usoId: string, m: Material, pv: Previa): Promise<Resultado> {
  const uso: Uso = { entrada: null, saida: null };
  const terminar = async (r: Resultado, letras: number | null = null) => {
    const { error } = await admin.rpc("ata_ia_terminar", { p_uso: usoId, p_resultado: r, p_letras: letras, p_entrada: uso.entrada, p_saida: uso.saida });
    if (error) console.error("ia-ata terminar", error.code);
    return r;
  };
  try {
    const ate = Date.now() + LIMITE_MS;
    let r = await chamar(pv, ate, uso);
    if (r === "formato") r = await chamar(pv, ate, uso); // uma vez mais, dentro do mesmo minuto
    if (typeof r === "string") return await terminar(r);
    const letras = r.reduce((n, x) => n + x.texto.length, 0);
    const { data, error } = await admin.rpc("ata_ia_gravar", { p_uso: usoId, p_partes: devolver(pv, r, m.loja.cidade), p_letras: letras, p_entrada: uso.entrada, p_saida: uso.saida });
    if (error) { console.error("ia-ata gravar", error.code); return await terminar("servico", letras); }
    return data as Resultado;
  } catch (e) {
    console.error("ia-ata", e instanceof Error ? e.name : "erro");
    return await terminar("servico");
  }
}

async function estado(banco: Banco, corpo: Record<string, unknown>) {
  const { data, error } = await banco.rpc("ata_ia_estado", { p_loja: id(corpo.loja, "a Loja"), p_ata: corpo.ata_id ? id(corpo.ata_id, "a ata") : null });
  if (error) doBanco(error);
  return resposta({ ...(data as object), servico: SERVICO, simulado: SIMULADA });
}

async function previa(banco: Banco, corpo: Record<string, unknown>) {
  const { m, pv, marca } = await preparar(banco, id(corpo.ata_id, "a ata"), lerRespostas(corpo.respostas));
  return resposta({
    texto: pv.texto, avisos: pv.avisos, exemplo: pv.exemplo, anotadas: pv.anotadas, nada: pv.partes.length === 0, marca, simulado: SIMULADA,
    quadro: pv.avisos.length || corpo.respostas ? m.pessoas.filter((p) => p.tipo === "irmao" || (p.tipo === "visitante" && !p.so_completo)).map((p) => ({ id: p.id, nome: p.nome })).sort((a, b) => a.nome.localeCompare(b.nome, "pt-BR")) : [],
  });
}

async function escrever(banco: Banco, usuario: string, corpo: Record<string, unknown>) {
  const ata = id(corpo.ata_id, "a ata");
  const { m, pv, marca } = await preparar(banco, ata, lerRespostas(corpo.respostas));
  if (pv.avisos.length || corpo.marca !== marca) throw new Falha("As anotações mudaram. Confira de novo o que vai sair.", 409);
  if (!pv.partes.length) throw new Falha("Não há anotação para mandar. Use as frases da Loja.");
  const { data, error } = await admin.rpc("ata_ia_comecar", { p_ata: ata, p_user: usuario, p_marca: marca, p_modelo: SIMULADA ? "simulado" : MODELO, p_letras: pv.texto.length });
  if (error) doBanco(error);
  const c = data as { novo: boolean; uso?: string; situacao?: string };
  if (!c.novo) return resposta({ resultado: c.situacao });
  // continua mesmo que a pessoa saia da página
  const tarefa = trabalhar(c.uso!, m, pv);
  if (typeof EdgeRuntime !== "undefined") EdgeRuntime.waitUntil(tarefa);
  const r = await tarefa;
  if (r === "ok") return resposta({ resultado: "ok" });
  if (r === "descartado") throw new Falha("A ata foi aprovada enquanto o texto era escrito. Nada mudou.", 409);
  return resposta({ resultado: r, erro: NAO_RESPONDEU });
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  try {
    if (req.method !== "POST") throw new Falha("Pedido inválido.", 405);
    const banco = usuarioDe(req.headers.get("Authorization") ?? "");
    const { data: u } = await banco.auth.getUser();
    if (!u.user) throw new Falha("Faça login.", 401);
    const corpo = (await req.json().catch(() => null)) as Record<string, unknown> | null;
    if (!corpo || typeof corpo !== "object") throw new Falha("Pedido inválido.");
    if (corpo.acao === "estado") return await estado(banco, corpo);
    if (corpo.acao === "previa") return await previa(banco, corpo);
    if (corpo.acao === "escrever") return await escrever(banco, u.user.id, corpo);
    throw new Falha("Pedido inválido.");
  } catch (e) {
    if (e instanceof Falha) return resposta({ erro: e.message }, e.status);
    console.error("ia-ata", e instanceof Error ? `${e.name} ${/^banco /.test(e.message) ? e.message : ""}` : "erro");
    return resposta({ erro: "Não foi possível falar com o sistema agora. As suas anotações estão salvas." }, 500);
  }
});

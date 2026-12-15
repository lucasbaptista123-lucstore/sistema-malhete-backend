// Cliente de WhatsApp das edge functions do Sistema Malhete: UazAPI ou Evolution API, pelo provedor da Loja.
// UazAPI: servidor e admintoken são da PLATAFORMA (secrets UAZAPI_URL / UAZAPI_ADMIN_TOKEN).
// Evolution (15/12/2026, a UazAPI caiu): servidor próprio da plataforma (EVOLUTION_URL, com valor padrão) e chave geral
// EVOLUTION_API_KEY só para criar instância; o resto usa o token da instância, que fica no Vault (whatsapp_credenciais).
// Cada Loja tem a própria instância. Fora deste arquivo nenhuma função fala com o provedor direto.
import { admin, Falha } from "./asaas.ts";

const URL_BASE = (Deno.env.get("UAZAPI_URL") ?? "").replace(/\/+$/, "");
const ADMIN_TOKEN = Deno.env.get("UAZAPI_ADMIN_TOKEN") ?? "";
const EVO_URL = (Deno.env.get("EVOLUTION_URL") || "https://n8n-evolution-api.pgnars.easypanel.host").replace(/\/+$/, "");
const EVO_KEY = Deno.env.get("EVOLUTION_API_KEY") ?? "";

export type Credencial = { token: string; instancia: string; webhook_token: string; status: string; provedor?: string };
export const ehEvolution = (c: Credencial) => c.provedor === "evolution";

async function chamar(url: string, method: string, headers: Record<string, string>, body: unknown, nome: string) {
  const r = await fetch(url, {
    method, headers: { "Content-Type": "application/json", Accept: "application/json", ...headers },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const texto = await r.text();
  const json = texto ? (() => { try { return JSON.parse(texto); } catch { return { texto }; } })() : null;
  // http: código devolvido pelo servidor (401/404 = instância apagada lá, dá para recriar)
  if (r.status === 401) throw Object.assign(new Falha("O servidor de WhatsApp recusou o acesso desta loja.", 502), { http: 401 });
  if (!r.ok) {
    const msg = json?.error ?? json?.message ?? json?.response?.message ?? `erro ${r.status}`;
    throw Object.assign(new Falha(`${nome}: ${Array.isArray(msg) ? msg.join("; ") : typeof msg === "string" ? msg : JSON.stringify(msg)}`, 502), { http: r.status });
  }
  return json;
}

export async function uazapi(caminho: string, init: { method?: string; token?: string; admin?: boolean; body?: unknown } = {}) {
  if (!URL_BASE) throw new Falha("WhatsApp ainda não configurado na plataforma.", 500);
  const h: Record<string, string> = {};
  if (init.admin) h["admintoken"] = ADMIN_TOKEN;
  if (init.token) h["token"] = init.token;
  return await chamar(`${URL_BASE}${caminho}`, init.method ?? "GET", h, init.body, "WhatsApp");
}

export async function evolution(caminho: string, init: { method?: string; token?: string; admin?: boolean; body?: unknown } = {}) {
  const chave = init.admin ? EVO_KEY : (init.token ?? "");
  if (!chave) throw new Falha("Falta a chave da Evolution na plataforma para criar o WhatsApp da Loja.", 503);
  return await chamar(`${EVO_URL}${caminho}`, init.method ?? "GET", { apikey: chave }, init.body, "WhatsApp");
}

const inst = (c: Credencial) => encodeURIComponent(c.instancia);
/** Destino na Evolution: só os dígitos (grupo e @lid ficam como estão). */
const destinoEvo = (numero: string) => /@(g\.us|lid)$/.test(numero) ? numero : numero.split("@")[0].replace(/\D/g, "");

export const temAdmin = () => !!ADMIN_TOKEN;
export const temEvolution = () => !!EVO_KEY;

export async function credencialWhats(loja: string): Promise<Credencial | null> {
  const { data, error } = await admin.rpc("whatsapp_credenciais", { p_loja: loja });
  if (error) throw new Falha("Não foi possível ler a integração de WhatsApp.", 500);
  return ((data ?? [])[0] as Credencial) ?? null;
}

/** Número brasileiro para o WhatsApp: só dígitos, com 55. */
export function numeroWhats(tel: string) {
  const d = tel.replace(/\D/g, "");
  return d.length <= 11 ? `55${d}` : d;
}

type StatusInst = { instance?: { status?: string; qrcode?: string; paircode?: string; profileName?: string }; status?: { connected?: boolean; jid?: { user?: string } | null } };

/** Consulta a instância e grava o estado (conectado / conectando / desconectado). */
export async function atualizarStatus(loja: string, c: Credencial) {
  if (ehEvolution(c)) {
    const cs = await evolution(`/instance/connectionState/${inst(c)}`, { token: c.token }) as { instance?: { state?: string } };
    const estado = cs?.instance?.state ?? "close";
    const status = estado === "open" ? "conectado" : estado === "connecting" ? "conectando" : "desconectado";
    let numero: string | null = null, perfil: string | null = null;
    try {
      const l = await evolution(`/instance/fetchInstances?instanceName=${inst(c)}`, { token: c.token }) as { ownerJid?: string; profileName?: string }[];
      const i = Array.isArray(l) ? l[0] : null;
      numero = i?.ownerJid ? String(i.ownerJid).split("@")[0] : null;
      perfil = i?.profileName ?? null;
    } catch (e) {
      console.error("dados da instância", e);
    }
    await admin.rpc("whatsapp_atualizar", { p_loja: loja, p_status: status, p_numero: numero, p_perfil: perfil, p_erro: null });
    return { status, qrcode: null as string | null, paircode: null as string | null, numero };
  }
  const st = (await uazapi("/instance/status", { token: c.token })) as StatusInst;
  const bruto = st.instance?.status ?? (st.status?.connected ? "connected" : "disconnected");
  const status = bruto === "connected" ? "conectado" : bruto === "connecting" ? "conectando" : "desconectado";
  const numero = st.status?.jid?.user ?? null;
  await admin.rpc("whatsapp_atualizar", { p_loja: loja, p_status: status, p_numero: numero, p_perfil: st.instance?.profileName ?? null, p_erro: null });
  return { status, qrcode: st.instance?.qrcode || null, paircode: st.instance?.paircode || null, numero };
}

/** Webhook da instância apontando para esta plataforma (mensagens recebidas e conexão). */
export async function configurarWebhook(loja: string, c: Credencial, supabaseUrl: string) {
  const url = `${supabaseUrl}/functions/v1/whatsapp-webhook?loja=${loja}&t=${c.webhook_token}`;
  if (ehEvolution(c)) {
    // número compartilhado com outro sistema (aviso já ligado num roteador do n8n, que repassa ao Malhete): não mexe
    const atual = await evolution(`/webhook/find/${inst(c)}`, { token: c.token }).catch(() => null) as { enabled?: boolean; url?: string } | null;
    if (atual?.enabled && atual.url && !atual.url.includes("/functions/v1/whatsapp-webhook") && /\/webhook\/evo-/.test(atual.url)) return;
    await evolution(`/webhook/set/${inst(c)}`, { method: "POST", token: c.token, body: {
      webhook: { enabled: true, url, byEvents: false, base64: false, events: ["MESSAGES_UPSERT", "CONNECTION_UPDATE"] },
    } });
    return;
  }
  await uazapi("/webhook", {
    method: "POST", token: c.token,
    body: {
      enabled: true,
      url,
      events: ["messages", "connection"],
      excludeMessages: ["wasSentByApi", "isGroupYes", "fromMeYes"],
    },
  });
}

// Texto do botão de link pelo destino (o WhatsApp corta botão com mais de 20 letras).
const ROTULOS: [RegExp, string][] = [
  [/\/convite\//, "Acessar o sistema"],
  [/\/tronco\//, "Escolher o valor"],
  [/\/app\/assinaturas/, "Assinar"],
  [/\/app\/mensalidades/, "Pagar pelo sistema"],
  [/\/app\/trabalhos\/novo/, "Enviar o trabalho"],
  [/\/app\/(trabalhos|vigilancia)/, "Abrir o trabalho"],
  [/\/app\/chancelaria\/justificativas/, "Ver justificativas"],
  [/\/app\/chancelaria\/sessoes/, "Abrir a sessão"],
  [/\/app\/agenda/, "Ver na agenda"],
  [/\/app\/atas/, "Ler a ata"],
];

/**
 * Mensagem que termina num link vira texto + botão (25/11, pedido do Lucas: o link solto chegava num cartão feio,
 * com o endereço exposto). A última linha com o link sai do texto: "Avalie em: https://..." some e vira o botão
 * "Abrir o trabalho"; link sozinho na linha leva junto os dois-pontos da frase de cima.
 */
export function linkEmBotao(msg: string): { texto: string; botao: string } | null {
  const linhas = msg.replace(/\s+$/, "").split("\n");
  const m = linhas[linhas.length - 1].match(/^(.*?)\s*(https?:\/\/\S+)$/);
  if (!m) return null;
  const url = m[2];
  linhas.pop();
  if (!m[1].trim() && linhas.length && /:\s*$/.test(linhas[linhas.length - 1])) {
    linhas[linhas.length - 1] = linhas[linhas.length - 1].replace(/\s*:\s*$/, ".");
  }
  const texto = linhas.join("\n").replace(/\s+$/, "");
  if (!texto) return null;
  const rotulo = ROTULOS.find(([re]) => re.test(url))?.[1] ?? "Abrir no sistema";
  return { texto, botao: `${rotulo}|${url}` };
}

/** Texto simples, sem prévia de link. */
export async function enviarSimples(c: Credencial, numero: string, texto: string, delay = 1200, lerConversa = false) {
  if (ehEvolution(c)) {
    await evolution(`/message/sendText/${inst(c)}`, { method: "POST", token: c.token, body: {
      number: destinoEvo(numero), text: texto, delay, linkPreview: false,
    } });
    return;
  }
  await uazapi("/send/text", { method: "POST", token: c.token, body: { number: numero, text: texto, linkPreview: false, delay, readchat: lerConversa } });
}

/**
 * Mensagem com botões. Escolhas no formato da UazAPI: "Texto|id" (resposta), "Texto|copy:CÓDIGO" (copiar),
 * "Texto|https://…" (link). Na Evolution a 1ª linha vira o título (ela monta "*título*" + texto), sem asteriscos.
 * Erro sobe para quem chamou, que manda em texto.
 */
export async function enviarBotoes(c: Credencial, numero: string, texto: string, escolhas: string[], rodape = "Sistema Malhete", delay = 1200) {
  if (!ehEvolution(c)) {
    await uazapi("/send/menu", { method: "POST", token: c.token, body: {
      number: numero, type: "button", text: texto, choices: escolhas, footerText: rodape, delay,
    } });
    return;
  }
  const buttons = escolhas.map((ch) => {
    const k = ch.indexOf("|");
    const rotulo = (k < 0 ? ch : ch.slice(0, k)).slice(0, 20);
    const valor = k < 0 ? ch : ch.slice(k + 1);
    if (valor.startsWith("copy:")) return { type: "copy", displayText: rotulo, copyCode: valor.slice(5) };
    if (/^https?:\/\//.test(valor)) return { type: "url", displayText: rotulo, url: valor };
    return { type: "reply", displayText: rotulo, id: valor };
  });
  const linhas = texto.replace(/^\s+/, "").split("\n");
  const titulo = (linhas.shift() ?? "").replace(/\*/g, "").trim();
  const resto = linhas.join("\n").replace(/^\n+/, "");
  await evolution(`/message/sendButtons/${inst(c)}`, { method: "POST", token: c.token, body: {
    number: destinoEvo(numero), title: titulo || "Sistema Malhete", description: resto || " ", footer: rodape, buttons, delay,
  } });
}

export type ItemLote = { number: string; type: "button" | "text"; text: string; footerText?: string; choices?: string[] };

/**
 * Lote com intervalo aleatório entre mensagens (contra bloqueio). UazAPI: /sender/advanced (a fila é dela).
 * Evolution: a fila corre aqui mesmo, em segundo plano; perto do limite de tempo da função, ela chama a si mesma
 * (acao lote_continuar, com a senha das rotinas) com o que falta.
 */
export async function enviarLote(loja: string, c: Credencial, itens: ItemLote[], delayMin: number, delayMax: number, info: string) {
  if (!ehEvolution(c)) {
    const lote = await uazapi("/sender/advanced", { method: "POST", token: c.token, body: { delayMin, delayMax, info, messages: itens } });
    return { folder_id: (lote?.folder_id as string | undefined) ?? null };
  }
  EdgeRuntime.waitUntil(loteEvolution(loja, c, itens, delayMin, delayMax, info).catch((e) => console.error("lote evolution", info, e)));
  return { folder_id: "evolution" };
}

declare const EdgeRuntime: { waitUntil(p: Promise<unknown>): void };
const espera = (ms: number) => new Promise((r) => setTimeout(r, ms));

export async function loteEvolution(loja: string, c: Credencial, itens: ItemLote[], delayMin: number, delayMax: number, info: string) {
  const inicio = Date.now();
  for (const [k, m] of itens.entries()) {
    try {
      if (m.type === "button" && m.choices?.length) {
        try {
          await enviarBotoes(c, m.number, m.text, m.choices, m.footerText ?? "Sistema Malhete", 1200);
        } catch (e) {
          console.error("botões do lote", info, e);
          await enviarSimples(c, m.number, m.footerText ? `${m.text}\n\n${m.footerText}` : m.text, 1200);
        }
      } else {
        await enviarSimples(c, m.number, m.text, 1200);
      }
    } catch (e) {
      console.error("lote evolution: mensagem", info, k, e);
    }
    const resto = itens.slice(k + 1);
    if (!resto.length) return;
    const pausa = (delayMin + Math.random() * Math.max(0, delayMax - delayMin)) * 1000;
    // a função tem uns 400 s de vida: antes disso, passa o resto para uma chamada nova
    if (Date.now() - inicio + pausa > 300_000) {
      await espera(pausa);
      await fetch(`${Deno.env.get("SUPABASE_URL")}/functions/v1/whatsapp`, {
        method: "POST",
        headers: { "Content-Type": "application/json", "x-cron-secret": Deno.env.get("CRON_SECRET") ?? "",
          apikey: Deno.env.get("SUPABASE_ANON_KEY") ?? "", Authorization: `Bearer ${Deno.env.get("SUPABASE_ANON_KEY") ?? ""}` },
        body: JSON.stringify({ acao: "lote_continuar", loja_id: loja, itens: resto, delayMin, delayMax, info }),
      });
      return;
    }
    await espera(pausa);
  }
}

/** Cria a instância da Loja na Evolution (chave geral) e guarda o token no cofre. */
export async function criarInstanciaEvolution(loja: string) {
  if (!temEvolution()) throw new Falha("Falta configurar a chave da Evolution na plataforma para criar o WhatsApp da Loja.", 503);
  const nome = `malhete-${loja.slice(0, 8)}-${Date.now().toString(36)}`;
  const nova = await evolution("/instance/create", { method: "POST", admin: true, body: {
    instanceName: nome, integration: "WHATSAPP-BAILEYS", qrcode: false,
    rejectCall: false, groupsIgnore: true, alwaysOnline: false, readMessages: false, readStatus: false, syncFullHistory: false,
  } }) as { hash?: string | { apikey?: string }; instance?: { instanceName?: string } };
  const token = typeof nova?.hash === "string" ? nova.hash : nova?.hash?.apikey;
  if (!token) throw new Falha("Não foi possível criar o WhatsApp da loja.", 502);
  await admin.rpc("whatsapp_salvar", { p_loja: loja, p_instancia: nova?.instance?.instanceName ?? nome, p_token: token, p_provedor: "evolution" });
}

/** Pede o QR code (ou código de pareamento) para ler no celular da Loja. */
export async function pedirConexao(c: Credencial) {
  if (ehEvolution(c)) {
    const r = await evolution(`/instance/connect/${inst(c)}`, { token: c.token }) as { base64?: string; pairingCode?: string | null };
    return { qrcode: r?.base64 ?? null, paircode: r?.pairingCode ?? null };
  }
  await uazapi("/instance/connect", { method: "POST", token: c.token, body: {} });
  return null;
}

export async function desconectarInstancia(c: Credencial) {
  if (ehEvolution(c)) {
    await evolution(`/instance/logout/${inst(c)}`, { method: "DELETE", token: c.token });
    return;
  }
  await uazapi("/instance/disconnect", { method: "POST", token: c.token, body: {} });
}

/** Envia um texto; se terminar num link, o link vai num botão. Sem botão (servidor recusou), texto sem prévia. */
export async function enviarTexto(c: Credencial, numero: string, texto: string, delay = 1200, lerConversa = false) {
  const lb = linkEmBotao(texto);
  if (lb) {
    try {
      await enviarBotoes(c, numero, lb.texto, [lb.botao], "Sistema Malhete", delay);
      return;
    } catch (e) {
      console.error("botão de link", e);
    }
  }
  await enviarSimples(c, numero, texto, delay, lerConversa);
}

/** Resposta a quem escreveu (marca a conversa como lida, como antes). */
export async function responder(c: Credencial, numero: string, texto: string) {
  await enviarTexto(c, numero, texto, 1200, true);
}

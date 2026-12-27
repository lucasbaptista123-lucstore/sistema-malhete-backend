// Sistema Malhete — recebe os eventos do WhatsApp (UazAPI) de cada loja.
// URL configurada ao conectar: …/functions/v1/whatsapp-webhook?loja=<id>&t=<token da loja>
// Responde 200 na hora (recomendação da UazAPI) e processa em seguida: botões e textos dos irmãos
// viram confirmação de presença, motivo ou justificativa, e o irmão recebe a resposta.
import { admin, asaas, credencial, iguais, resposta } from "../_shared/asaas.ts";
import { credencialWhats, ehEvolution, enviarBotoes, enviarSimples, numeroWhats, responder, type Credencial } from "../_shared/uazapi.ts";
import { pixCopiaECola } from "../_shared/pix.ts";
import { qrTitulos, qrTronco } from "../_shared/tronco.ts";

declare const EdgeRuntime: { waitUntil(p: Promise<unknown>): void };

type Mensagem = {
  messageid?: string; id?: string; chatid?: string; sender?: string; sender_pn?: string; fromMe?: boolean; isGroup?: boolean;
  text?: string; buttonOrListid?: string; wasSentByApi?: boolean;
};

/**
 * Aviso da Evolution (15/12/2026) no formato que o resto deste arquivo já lê (o da UazAPI).
 * Conversa pelo @lid: o telefone vem no campo alternativo. Toque em botão: o id vem em um destes formatos,
 * conforme o aparelho: buttonsResponseMessage, templateButtonReplyMessage, interactiveResponseMessage (paramsJson) ou lista.
 */
export function daEvolution(b: Record<string, unknown>): Record<string, unknown> {
  const ev = String(b.event ?? "").toLowerCase().replace(/_/g, ".");
  const d = (b.data ?? {}) as Record<string, any>;
  if (ev === "connection.update") {
    const st = String(d.state ?? "");
    return { EventType: "connection", instance: { status: st === "open" ? "connected" : st === "connecting" ? "connecting" : "disconnected" } };
  }
  if (ev !== "messages.upsert") return { EventType: ev || "vazio" };
  const key = (d.key ?? {}) as Record<string, any>;
  let m = (d.message ?? {}) as Record<string, any>;
  if (m.ephemeralMessage?.message) m = m.ephemeralMessage.message;
  if (m.viewOnceMessage?.message) m = m.viewOnceMessage.message;
  const remoto = String(key.remoteJid ?? "");
  const isGroup = remoto.endsWith("@g.us");
  const jids = [key.remoteJid, key.remoteJidAlt, key.senderPn, d.remoteJidAlt].filter(Boolean).map(String);
  const telefone = isGroup ? remoto : (jids.find((j) => j.endsWith("@s.whatsapp.net")) ?? remoto);
  let botao = m.buttonsResponseMessage?.selectedButtonId ?? m.templateButtonReplyMessage?.selectedId
    ?? m.listResponseMessage?.singleSelectReply?.selectedRowId ?? null;
  const nf = m.interactiveResponseMessage?.nativeFlowResponseMessage;
  if (!botao && nf?.paramsJson) {
    try { botao = JSON.parse(nf.paramsJson)?.id ?? null; } catch { botao = null; }
  }
  const texto = m.conversation ?? m.extendedTextMessage?.text ?? m.buttonsResponseMessage?.selectedDisplayText
    ?? m.templateButtonReplyMessage?.selectedDisplayText ?? m.interactiveResponseMessage?.body?.text
    ?? m.imageMessage?.caption ?? m.videoMessage?.caption ?? m.documentMessage?.caption ?? "";
  return {
    EventType: "messages",
    message: {
      messageid: String(key.id ?? ""), chatid: telefone, sender_pn: isGroup ? "" : telefone, fromMe: key.fromMe === true, isGroup,
      text: String(texto ?? ""), buttonOrListid: botao ? String(botao) : "", wasSentByApi: false,
    },
  };
}

async function processar(loja: string, corpo0: Record<string, unknown>) {
  const c = await credencialWhats(loja);
  if (!c) return;
  const evo = typeof corpo0.event === "string" && corpo0.data !== undefined;
  // o aviso traz o token da instância (UazAPI: token; Evolution: apikey): tem que ser o desta loja
  const tokAviso = evo ? corpo0.apikey : corpo0.token;
  if (typeof tokAviso === "string" && tokAviso && !iguais(tokAviso, c.token)) return;
  if (evo && !ehEvolution(c)) return;
  const corpo = evo ? daEvolution(corpo0) : corpo0;

  if (corpo.EventType === "connection") {
    const inst = (corpo.instance ?? {}) as { status?: string };
    const st = inst.status === "connected" ? "conectado" : inst.status === "connecting" ? "conectando" : inst.status ? "desconectado" : null;
    if (st) await admin.rpc("whatsapp_atualizar", { p_loja: loja, p_status: st, p_numero: null, p_perfil: null, p_erro: null });
    return;
  }
  if (corpo.EventType !== "messages") return;

  const m = (corpo.message ?? {}) as Mensagem;
  if (m.fromMe || m.isGroup || m.wasSentByApi) return;
  const id = m.messageid ?? m.id;
  if (id) {
    const { data: nova } = await admin.rpc("whatsapp_nova_mensagem", { p_loja: loja, p_id: id });
    if (nova === false) return;
  }
  const telefone = m.sender_pn || m.chatid || m.sender || "";
  if (!telefone) return;

  // botões da cobrança: "Pagar com PIX" responde só com o código copia e cola; "Pagar pelo Malhete", com o link
  if (m.buttonOrListid?.startsWith("pag:")) {
    const [, opcao, tok] = m.buttonOrListid.split(":");
    const { data: p } = await admin.rpc("whatsapp_pagamento", { p_loja: loja, p_telefone: telefone, p_token: tok ?? "" });
    if (!p) return;
    const destino = m.chatid || telefone;
    const titulos = (p.titulos ?? []) as {
      id: string; asaas_id: string | null; pix: string | null; descricao: string; valor: number; atualizado: number;
    }[];
    if (!titulos.length) return await responder(c, destino, "Esta cobrança já está paga. Obrigado, irmão!");
    // irmão que ainda não acessa o sistema (sem login): em vez do link, já manda o PIX
    if (opcao === "app" && p.tem_acesso !== false) {
      return await responder(c, destino, `Pague pelo Malhete, em Minhas mensalidades (QR Code e PIX copia e cola):\n${p.link}`);
    }
    const codigos: { cod: string; valor: number; descricao: string; expira?: string | null }[] = [];
    // sem cobrança no Asaas (irmão sem CPF): um copia e cola só, na chave da Loja, com o total atualizado;
    // a baixa vem quando o PIX cai e o sistema reconhece quem pagou
    const semAsaas = titulos.filter((t) => !t.asaas_id && !t.pix);
    const totalSemAsaas = Math.round(semAsaas.reduce((s, t) => s + Number(t.atualizado ?? t.valor), 0) * 100) / 100;
    for (const t of titulos.filter((x) => x.asaas_id || x.pix).slice(0, 3)) {
      let pix = t.pix;
      if (!pix && t.asaas_id) {
        try {
          const qr = await asaas(await credencial(loja), `/payments/${t.asaas_id}/pixQrCode`);
          pix = qr?.payload ?? null;
          if (pix) await admin.from("titulos").update({ pix_copia_cola: pix }).eq("id", t.id);
        } catch (e) {
          console.error("pix copia e cola", t.id, e);
        }
      }
      if (pix) codigos.push({ cod: pix, valor: Number(t.atualizado ?? t.valor), descricao: t.descricao });
    }
    if (semAsaas.length && p.chave && totalSemAsaas > 0) {
      // com Asaas, um QR estático feito por ele (sem taxa, baixa sozinha); sem Asaas, o código na chave da Loja
      let qr: { payload: string; valor: number; expira: string } | null = null;
      try {
        qr = await qrTitulos(loja, semAsaas.map((t) => t.id));
      } catch (e) {
        console.error("pix das contas pelo Asaas", e);
        return await responder(c, destino, "Não consegui gerar o PIX agora. Tente de novo em alguns minutos, por favor.");
      }
      codigos.push({
        cod: qr?.payload ?? pixCopiaECola({
          chave: p.chave, nome: p.titular ?? "", cidade: p.cidade ?? "", valor: totalSemAsaas, txid: "***",
        }),
        valor: qr?.valor ?? totalSemAsaas,
        descricao: semAsaas.length === 1 ? semAsaas[0].descricao : `${semAsaas.length} contas da Loja`,
        expira: qr?.expira ?? null,
      });
    }
    if (!codigos.length) return await responder(c, destino, `Não consegui gerar o PIX agora. Pague pelo Malhete:\n${p.link}`);
    // cada código num botão "Copiar código PIX" (no texto solto o WhatsApp vira o endereço em link e copia pela metade)
    for (const [k, x] of codigos.entries()) {
      const texto = codigos.length === 1
        ? "Toque em Copiar código PIX, abra o app do seu banco e escolha PIX copia e cola. A baixa é automática."
        : `Cobrança ${k + 1} de ${codigos.length}: toque em Copiar código PIX e cole no app do banco. A baixa é automática.`;
      await enviarCodigoPix(c, loja, telefone, destino, texto, x.cod, x.valor, x.descricao, x.expira ?? null);
    }
    return;
  }

  // convite a irmão de outra Loja: "Estarei presente" / "Não comparecerei" (cv:sim|nao:<token>); confere o telefone de quem tocou
  if (m.buttonOrListid?.startsWith("cv:")) {
    const [, opcao, tok] = m.buttonOrListid.split(":");
    const { data: t } = await admin.rpc("convite_responder", {
      p_loja: loja, p_telefone: telefone, p_token: tok ?? "", p_resposta: opcao ?? "",
    });
    if (typeof t === "string" && t) await responder(c, m.chatid || telefone, t);
    return;
  }

  // Tronco da sessão: botão de valor manda o PIX desse valor; "Outro valor" pergunta o valor e o irmão responde
  // em texto (whatsapp_tronco_texto); "Já paguei" (Loja sem Asaas) avisa o Tesoureiro. Quem deu quanto não aparece.
  if (m.buttonOrListid?.startsWith("tronco:")) {
    const [, opcao, tok] = m.buttonOrListid.split(":");
    const { data: r } = await admin.rpc("whatsapp_tronco", {
      p_loja: loja, p_telefone: telefone, p_token: tok ?? "", p_opcao: opcao ?? "",
    });
    if (!r) return;
    return await responderTronco(c, loja, telefone, m.chatid || telefone, r);
  }
  if (!m.buttonOrListid && m.text) {
    const { data: r } = await admin.rpc("whatsapp_tronco_texto", { p_loja: loja, p_telefone: telefone, p_texto: m.text });
    if (r) return await responderTronco(c, loja, telefone, m.chatid || telefone, r);
  }

  // resposta à pergunta da refeição depois da reunião: botão "Fico" / "Não fico" (fica:sim|nao:<token>) ou escrita
  const escrita = m.buttonOrListid ? null : /^(n[aã]o\s+)?fico[.!]?$/i.exec((m.text ?? "").normalize("NFC").trim());
  if (m.buttonOrListid?.startsWith("fica:") || escrita) {
    const [, opcao, tok] = (m.buttonOrListid ?? "").split(":");
    const { data: t } = await admin.rpc("whatsapp_agape_responder", {
      p_loja: loja, p_telefone: telefone, p_fica: escrita ? !escrita[1] : opcao === "sim", p_token: escrita ? null : (tok ?? ""),
    });
    if (typeof t === "string" && t) return await responder(c, m.chatid || telefone, t);
    if (!escrita) return;
  }

  // "1" / "2" de convidado (quem não é irmão da Loja e tem convite aberto)
  if (!m.buttonOrListid && m.text) {
    const { data: t } = await admin.rpc("convite_texto", { p_loja: loja, p_telefone: telefone, p_texto: m.text });
    if (typeof t === "string" && t) return await responder(c, m.chatid || telefone, t);
  }

  const { data: texto } = m.buttonOrListid
    ? await admin.rpc("whatsapp_botao", { p_loja: loja, p_telefone: telefone, p_botao: m.buttonOrListid })
    : await admin.rpc("whatsapp_texto", { p_loja: loja, p_telefone: telefone, p_texto: m.text ?? "" });
  if (typeof texto === "string" && texto) {
    await responder(c, m.chatid || telefone, texto);
    await perguntarSeFica(c, loja, telefone, m.chatid || telefone, m.buttonOrListid || null);
  }
}

/**
 * Sessão com ágape: depois de "Estarei presente", pergunta uma vez só se o irmão fica (o banco marca que já perguntou).
 * Texto discreto, sem a palavra ágape. Se os botões falharem, vai em texto e ele responde escrevendo.
 */
async function perguntarSeFica(c: Credencial, loja: string, telefone: string, destino: string, botao: string | null) {
  const { data: tok } = await admin.rpc("whatsapp_agape_perguntar", { p_loja: loja, p_telefone: telefone, p_botao: botao });
  if (typeof tok !== "string" || !tok) return;
  const texto = "Depois da reunião haverá uma refeição. Você fica?";
  try {
    await enviarBotoes(c, numeroWhats(telefone), texto, [`Fico|fica:sim:${tok}`, `Não fico|fica:nao:${tok}`], "Sistema Malhete", 1500);
  } catch (e) {
    console.error("pergunta da refeição", e);
    await responder(c, destino, `${texto} Responda Fico ou Não fico.`);
  }
}

/**
 * PIX copia e cola num botão "Copiar código PIX" e, logo depois, um link para a página do PIX no sistema (/pix/<token>:
 * QR, valor e botão de copiar, sem login).
 * 28/11: em vários celulares o botão chega apagado; a reserva era o código sozinho em texto.
 * 12/12 (Marcelo e João Paulo): o código das cobranças do Asaas tem um endereço dentro (pix.asaas.com/qr/cobv/…), o
 * WhatsApp marca como link e o toque abria um "site" inexistente. Agora a reserva é o link da página. Se o link não
 * puder ser criado, volta o código em texto.
 */
async function enviarCodigoPix(
  c: Credencial, loja: string, telefone: string, destino: string, texto: string, cod: string, valor: number,
  descricao: string | null, expira: string | null = null,
) {
  let link: string | null = null;
  try {
    // a página vale o mesmo que o QR (0148: conta em dia vale só até o último dia sem multa)
    const { data } = await admin.rpc("pix_link_criar", {
      p_loja: loja, p_codigo: cod, p_valor: valor, p_descricao: descricao, ...(expira ? { p_expira: expira } : {}),
    });
    if (typeof data === "string" && /^https?:\/\//.test(data)) link = data;
  } catch (e) {
    console.error("link da página do PIX", e);
  }
  const reserva = link
    ? "Se o botão aparecer apagado, toque no link da mensagem de baixo."
    : "Se o botão aparecer apagado, segure a mensagem de baixo, toque em Copiar e cole no app do banco.";
  try {
    await enviarBotoes(c, numeroWhats(telefone), `${texto}\n\n${reserva}`, [`Copiar código PIX|copy:${cod}`], "Sistema Malhete", 1200);
  } catch (e) {
    console.error("botão copiar PIX", e);
    await responder(c, destino, link
      ? texto.replace(/Toque em Copiar código PIX/, "Toque no link da próxima mensagem")
      : texto.replace(/Toque em Copiar código PIX/, "Segure a próxima mensagem, toque em Copiar"));
  }
  // em texto puro (botão de link também chega apagado nesses celulares), sem prévia e sem o "link vira botão"
  await enviarSimples(c, numeroWhats(telefone), link ? `Abrir o PIX e copiar o código:\n${link}` : cod, 1500);
}

type RespostaTronco = {
  texto?: string; link?: string; chave?: string | null; titular?: string | null; cidade?: string | null;
  valor?: number; token?: string; automatico?: boolean; contrib_id?: string; pix_copia_cola?: string | null;
};

/**
 * Resposta do Tronco no WhatsApp. O PIX vai num botão "Copiar código PIX" (copia o código exato): no texto solto o
 * WhatsApp marcava o e-mail da chave como link ("copiar e-mail" pegava só um pedaço) e o "***" como negrito, e os
 * irmãos colavam um código quebrado no banco (sessão de 13/11). Se o botão falhar, vai em texto como antes.
 */
async function responderTronco(c: Credencial, loja: string, telefone: string, destino: string, r: RespostaTronco) {
  if (r.texto) return await responder(c, destino, r.texto);
  if (r.link) return await responder(c, destino, `Escolha o valor nesta página e copie o PIX:\n${r.link}`);
  if (!r.chave) return await responder(c, destino, "A Loja ainda não cadastrou a chave PIX do Tronco. Contribua no saco, na sessão.");
  const valor = Number(r.valor);
  // com Asaas, o código vem do próprio Asaas (ele recusa código montado fora); sem Asaas, o sistema monta
  let cod: string | null = null;
  if (r.automatico && r.contrib_id) {
    try {
      cod = r.pix_copia_cola ?? (await qrTronco(r.contrib_id));
    } catch (e) {
      console.error("tronco qr asaas", e);
    }
    if (!cod) return await responder(c, destino, "Não consegui gerar o PIX agora. Tente de novo em alguns minutos, por favor.");
  }
  cod ??= pixCopiaECola({ chave: r.chave, nome: r.titular ?? "", cidade: r.cidade ?? "", valor, txid: "***" });
  const reais = valor.toLocaleString("pt-BR", { style: "currency", currency: "BRL" });
  const texto = `Tronco de Beneficência: ${reais}\n\nToque em Copiar código PIX, abra o app do seu banco e escolha PIX copia e cola.` +
    (r.automatico ? " A Tesouraria recebe a confirmação sozinha." : "");
  await enviarCodigoPix(c, loja, telefone, destino, texto, cod, valor, "Tronco de Beneficência");
  // sem Asaas o sistema não vê o PIX cair: o irmão avisa e o Tesoureiro confere no extrato
  if (!r.automatico && r.token) {
    try {
      await enviarBotoes(c, numeroWhats(telefone), "Depois de pagar, toque abaixo para a Tesouraria conferir.",
        [`Já paguei|tronco:pago:${r.token}`], "Sistema Malhete", 1500);
    } catch (e) {
      console.error("tronco já paguei", e);
    }
  }
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return resposta({ ok: true });
  const url = new URL(req.url);
  const loja = url.searchParams.get("loja") ?? "";
  const t = url.searchParams.get("t") ?? "";
  if (!/^[0-9a-f-]{36}$/.test(loja)) return resposta({ erro: "Loja inválida" }, 400);
  const { data: integ } = await admin.from("integracoes_whatsapp").select("webhook_token").eq("loja_id", loja).maybeSingle();
  if (!integ || !iguais(t, integ.webhook_token)) return resposta({ erro: "Não autorizado" }, 401);

  let corpo: Record<string, unknown>;
  try { corpo = await req.json(); } catch { return resposta({ ok: true }); }
  EdgeRuntime.waitUntil(processar(loja, corpo).catch((e) => console.error("whatsapp-webhook", loja, e)));
  return resposta({ ok: true });
});

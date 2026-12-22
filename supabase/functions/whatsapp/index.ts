// Sistema Malhete — WhatsApp da loja (UazAPI), chamado pelo app.
//   conectar     { loja_id }   cria a instância (se a plataforma tiver admintoken) ou usa a já vinculada,
//                              aponta o webhook e devolve o QR Code para ler no celular
//   status       { loja_id }   estado da conexão (e QR atualizado enquanto conecta)
//   desconectar  { loja_id }
//   enviar       { envio_id }  dispara em lote, com intervalo aleatório entre mensagens (contra bloqueio)
//   convidar     { sessao_id, ids, mensagem }  convites a irmãos de outras Lojas (sessao_convidados), mesmo lote
// Permissões conferidas no banco com o JWT de quem chamou.
import { admin, CORS, Falha, iguais, resposta, SUPABASE_URL, usuarioDe } from "../_shared/asaas.ts";
import { enviarPush, usuarioDoIrmao } from "../_shared/push.ts";
import {
  atualizarStatus, configurarWebhook, credencialWhats, criarInstanciaEvolution, desconectarInstancia, ehEvolution, enviarBotoes, enviarLote,
  enviarSimples, enviarTexto, linkEmBotao, loteEvolution, numeroWhats, pedirConexao, temAdmin, temEvolution, uazapi, type Credencial, type ItemLote,
} from "../_shared/uazapi.ts";

async function exigirRpc(usuario: ReturnType<typeof usuarioDe>, fn: string, args: Record<string, unknown>, msg: string) {
  const { data, error } = await usuario.rpc(fn, args);
  if (error || data !== true) throw new Falha(msg, 403);
}

async function pode(usuario: ReturnType<typeof usuarioDe>, loja: string, perms: string[]) {
  for (const p of perms) {
    const { data } = await usuario.rpc("tem_permissao", { p_loja: loja, p_perm: p });
    if (data === true) return true;
  }
  return false;
}

declare const EdgeRuntime: { waitUntil(p: Promise<unknown>): void };

// até 20 caracteres (limite do botão no WhatsApp); na tela é "Não poderei comparecer"
const BOTAO_SIM = "✅ Estarei presente";
const BOTAO_NAO = "❌ Não comparecerei";
const RODAPE_CONVOCACAO = "Toque em um dos botões. Se não aparecerem, responda 1 (sim) ou 2 (não).";
const RODAPE_JUSTIFICATIVA = "Se o botão não aparecer, basta responder esta mensagem com o motivo.";

type Envio = { id: string; loja_id: string; tipo: string; mensagem: string; canal: string };

/** Dispara um envio em lote pelo /sender/advanced (intervalo aleatório contra bloqueio). */
async function disparar(envio: Envio) {
  const c = await credencialWhats(envio.loja_id);
  if (!c || c.status !== "conectado") throw new Falha("O WhatsApp da loja não está conectado.");

  const { data: dests } = await admin.from("envio_destinatarios").select("id, telefone, token, irmaos(nome)").eq("envio_id", envio.id).eq("status", "pendente");
  const lista = ((dests ?? []) as unknown as { id: string; telefone: string | null; token: string; irmaos: { nome: string } | null }[])
    .filter((d) => d.telefone);
  // "{nome}" → primeiro nome de cada irmão; sem o marcador, a mensagem já começa chamando pelo nome
  const texto = (d: (typeof lista)[number]) => {
    const nome = (d.irmaos?.nome ?? "").trim().split(/\s+/)[0] ?? "";
    if (envio.mensagem.includes("{nome}")) return envio.mensagem.replaceAll("{nome}", nome);
    return nome ? `Irmão ${nome},\n\n${envio.mensagem}` : envio.mensagem;
  };
  if (!lista.length) return { enviados: 0, minutos: 0 };

  const messages = lista.map((d) => envio.tipo === "convocacao"
    ? { number: numeroWhats(d.telefone!), type: "button", text: texto(d), footerText: RODAPE_CONVOCACAO,
    choices: [`${BOTAO_SIM}|rsvp:sim:${d.token}`, `${BOTAO_NAO}|rsvp:nao:${d.token}`] }
    : envio.tipo === "justificativa"
      ? { number: numeroWhats(d.telefone!), type: "button", text: texto(d), footerText: RODAPE_JUSTIFICATIVA,
      choices: [`Justificar ausência|just:ok:${d.token}`] }
      : { number: numeroWhats(d.telefone!), type: "text", text: texto(d) });

  const lote = await enviarLote(envio.loja_id, c, messages as ItemLote[], 30, 45, `Malhete ${envio.tipo} ${envio.id}`);
  await admin.from("envio_destinatarios").update({ status: "enviado", enviado_em: new Date().toISOString() }).in("id", lista.map((d) => d.id));
  await admin.from("envios").update({ lote_externo: lote?.folder_id ?? null }).eq("id", envio.id);
  if (envio.tipo === "justificativa") await admin.rpc("whatsapp_abrir_justificativas", { p_envio: envio.id });
  // aproximação: ~14s por mensagem
  return { enviados: lista.length, minutos: Math.max(1, Math.round((lista.length * 14) / 60)) };
}

const RODAPE_CONVITE = "Toque em um dos botões. Se não aparecerem, responda 1 (sim) ou 2 (não).";

/** Convites da sessão (sessao_convidados) pelo /sender/advanced, com os mesmos botões da convocação (cv:…). */
async function dispararConvites(sessao: string, ids: string[], auth: string) {
  const { data: s } = await admin.from("sessoes").select("loja_id").eq("id", sessao).maybeSingle();
  if (!s) throw new Falha("Sessão não encontrada.");
  const c = await credencialWhats(s.loja_id);
  if (!c || c.status !== "conectado") throw new Falha("O WhatsApp da Loja não está conectado.");
  const { data: u } = await admin.auth.getUser(auth.replace(/^Bearer\s+/i, ""));
  const { data: linhas } = await admin.from("sessao_convidados")
    .select("id, token, mensagem, convidados(nome, telefone)").eq("sessao_id", sessao).in("id", ids);
  const lista = ((linhas ?? []) as unknown as {
    id: string; token: string; mensagem: string | null; convidados: { nome: string; telefone: string | null } | null;
  }[]).filter((d) => d.mensagem);
  const semTel = lista.filter((d) => !d.convidados?.telefone).map((d) => d.id);
  if (semTel.length) await admin.rpc("convites_marcar", { p_ids: semTel, p_status: "sem_telefone", p_usuario: u?.user?.id ?? null });
  const vai = lista.filter((d) => d.convidados?.telefone);
  if (!vai.length) return { enviados: 0, minutos: 0 };
  const texto = (d: (typeof vai)[number]) => {
    const nome = (d.convidados?.nome ?? "").trim().split(/\s+/)[0] ?? "";
    return d.mensagem!.includes("{nome}") ? d.mensagem!.replaceAll("{nome}", nome) : `Irmão ${nome},\n\n${d.mensagem}`;
  };
  const messages = vai.map((d) => ({
    number: numeroWhats(d.convidados!.telefone!), type: "button", text: texto(d), footerText: RODAPE_CONVITE,
    choices: [`${BOTAO_SIM}|cv:sim:${d.token}`, `${BOTAO_NAO}|cv:nao:${d.token}`],
  }));
  try {
    await enviarLote(s.loja_id, c, messages as ItemLote[], 30, 45, `Malhete convite ${sessao}`);
  } catch (e) {
    await admin.rpc("convites_marcar", { p_ids: vai.map((d) => d.id), p_status: "falhou", p_usuario: u?.user?.id ?? null, p_erro: String(e).slice(0, 300) });
    throw e;
  }
  await admin.rpc("convites_marcar", { p_ids: vai.map((d) => d.id), p_status: "enviado", p_usuario: u?.user?.id ?? null });
  return { enviados: vai.length, minutos: Math.max(1, Math.round((vai.length * 38) / 60)) };
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  if (req.method !== "POST") return resposta({ erro: "Método não permitido" }, 405);
  try {
    const corpo0 = await req.clone().json().catch(() => ({}));

    // ---- rotina (pg_cron a cada 2 min): envia os avisos da fila aos poucos, loja por loja
    if (corpo0.acao === "processar_fila") {
      if (!iguais(req.headers.get("x-cron-secret") ?? "", Deno.env.get("CRON_SECRET") ?? "")) throw new Falha("Não autorizado.", 401);
      const { data: fila } = await admin.rpc("notificacoes_proximas", { p_por_loja: 2 });
      const creds = new Map<string, Credencial | null>();
      let enviados = 0, falhas = 0;
      const itens = (fila ?? []) as { id: string; loja_id: string; telefone: string; mensagem: string; botoes: string[] | null }[];
      for (const [pos, n] of itens.entries()) {
        if (!creds.has(n.loja_id)) creds.set(n.loja_id, await credencialWhats(n.loja_id));
        const c = creds.get(n.loja_id);
        if (!c) continue;
        try {
          if (n.botoes?.length) {
            // botões de resposta (cobrança "Pagar com PIX" / "Pagar pelo Malhete", justificativa "Aceitar" / "Não aceitar"):
            // o link do fim do texto sai (botão de resposta e de link juntos não abrem no WhatsApp Web);
            // se o servidor recusar os botões, vai o texto inteiro, com o link, sem prévia
            const semLink = linkEmBotao(n.mensagem)?.texto ?? n.mensagem;
            try {
              await enviarBotoes(c, numeroWhats(n.telefone), semLink, n.botoes, "Sistema Malhete", 1500);
            } catch (e) {
              console.error("botões da fila", n.id, e);
              let texto = n.mensagem;
              if (n.botoes.some((b) => b.includes("|pag:"))) {
                const { data: link } = await admin.rpc("whatsapp_link_mensalidades");
                texto = `${n.mensagem}\n\nPague com PIX pelo sistema: ${link ?? ""}`;
              }
              await enviarSimples(c, numeroWhats(n.telefone), texto, 1500);
            }
          } else {
            // link no fim vira o botão (convite: "Acessar o sistema"), sem o cartão de prévia
            await enviarTexto(c, numeroWhats(n.telefone), n.mensagem, 1500);
          }
          await admin.from("notificacoes").update({ status: "enviado", enviado_em: new Date().toISOString(), erro: null }).eq("id", n.id);
          enviados++;
          // o mesmo aviso no celular, para quem ativou as notificações
          try {
            const { data: nt } = await admin.from("notificacoes").select("irmao_id").eq("id", n.id).single();
            const uid = nt ? await usuarioDoIrmao(nt.irmao_id as string) : null;
            if (uid) await enviarPush([uid], "Sistema Malhete", n.mensagem);
          } catch (e) {
            console.error("push da fila", n.id, e);
          }
        } catch (e) {
          await admin.from("notificacoes").update({ status: "falhou", erro: e instanceof Error ? e.message : "erro" }).eq("id", n.id);
          falhas++;
        }
        // intervalo entre mensagens da mesma loja (contra bloqueio): 30 a 45 s, pedido do Lucas
        // (sem esperar depois da última: a rodada termina antes da próxima, que começa em 1 min)
        if (pos < itens.length - 1) await new Promise((r) => setTimeout(r, 30000 + Math.random() * 15000));
      }
      return resposta({ ok: true, enviados, falhas });
    }

    // ---- continuação de um lote da Evolution (a própria função chama, perto do limite de tempo)
    if (corpo0.acao === "lote_continuar") {
      if (!iguais(req.headers.get("x-cron-secret") ?? "", Deno.env.get("CRON_SECRET") ?? "")) throw new Falha("Não autorizado.", 401);
      const c = await credencialWhats(String(corpo0.loja_id ?? ""));
      if (!c || !ehEvolution(c)) throw new Falha("Loja sem WhatsApp na Evolution.");
      const itens = (Array.isArray(corpo0.itens) ? corpo0.itens : []) as ItemLote[];
      EdgeRuntime.waitUntil(loteEvolution(String(corpo0.loja_id), c, itens, Number(corpo0.delayMin) || 30, Number(corpo0.delayMax) || 45,
        String(corpo0.info ?? "")).catch((e) => console.error("lote continuar", e)));
      return resposta({ ok: true, faltam: itens.length });
    }

    // ---- rotina (pg_cron 9h): no dia da sessão, lembra quem foi convocado e não respondeu
    if (corpo0.acao === "lembretes_sessao") {
      if (!iguais(req.headers.get("x-cron-secret") ?? "", Deno.env.get("CRON_SECRET") ?? "")) throw new Falha("Não autorizado.", 401);
      const { data: ids, error } = await admin.rpc("criar_lembretes_sessao");
      if (error) throw new Falha(error.message, 500);
      let enviados = 0;
      for (const id of (ids ?? []) as string[]) {
        const { data: envio } = await admin.from("envios").select("id, loja_id, tipo, mensagem, canal").eq("id", id).maybeSingle();
        if (!envio) continue;
        try { enviados += (await disparar(envio)).enviados; } catch (e) { console.error("lembrete", id, e); }
      }
      return resposta({ ok: true, lembretes: (ids ?? []).length, enviados });
    }

    const auth = req.headers.get("Authorization");
    if (!auth) throw new Falha("Faça login.", 401);
    const usuario = usuarioDe(auth);
    const corpo = corpo0;

    // ---- disparo de um envio
    if (corpo.acao === "enviar") {
      const { data: envio } = await admin.from("envios").select("id, loja_id, tipo, mensagem, canal, lote_externo, sessao_id").eq("id", String(corpo.envio_id ?? "")).maybeSingle();
      if (!envio) throw new Falha("Envio não encontrado.");
      if (envio.tipo === "convocacao") {
        // ordinária/magna: Venerável ou Chanceler; sessão de estudos: também quem tem sessoes.estudos (Vigilantes)
        const { data: ok } = await usuario.rpc("pode_gerir_sessao", { p_sessao: envio.sessao_id });
        if (ok !== true) throw new Falha("Sem permissão para este envio.", 403);
      } else {
        const perms = envio.tipo === "justificativa" ? ["chancelaria.editar", "sessoes.convocar"] : ["comunicacao.enviar"];
        if (!(await pode(usuario, envio.loja_id, perms))) throw new Falha("Sem permissão para este envio.", 403);
      }
      if (envio.canal !== "whatsapp") throw new Falha("Este envio não é pelo WhatsApp.");
      return resposta({ ok: true, ...(await disparar(envio)) });
    }

    // ---- convite a irmãos de outras Lojas (quem gere a sessão): mesmo lote com intervalo da convocação
    if (corpo.acao === "convidar") {
      const sessao = String(corpo.sessao_id ?? "");
      const ids = (Array.isArray(corpo.ids) ? corpo.ids : []).map(String).filter((x: string) => /^[0-9a-f-]{36}$/.test(x));
      if (!ids.length) throw new Falha("Escolha quem vai receber o convite.");
      const { data: n, error } = await usuario.rpc("convites_preparar", {
        p_sessao: sessao, p_ids: ids, p_mensagem: String(corpo.mensagem ?? ""),
      });
      if (error) throw new Falha(error.message, 403);
      if (!n) return resposta({ ok: true, enviados: 0, minutos: 0 });
      return resposta({ ok: true, ...(await dispararConvites(sessao, ids, auth)) });
    }

    const loja = String(corpo.loja_id ?? "");
    if (!/^[0-9a-f-]{36}$/.test(loja)) throw new Falha("Loja inválida.");

    if (corpo.acao === "status") {
      if (!(await pode(usuario, loja, ["loja.config", "secretaria.editar", "sessoes.convocar", "chancelaria.editar"]))) throw new Falha("Sem permissão.", 403);
      const c = await credencialWhats(loja);
      if (!c) return resposta({ ok: true, status: "sem_instancia" });
      return resposta({ ok: true, ...(await atualizarStatus(loja, c)) });
    }

    await exigirRpc(usuario, "whatsapp_pode_configurar", { p_loja: loja }, "Só o Venerável ou o Secretário conectam o WhatsApp da loja.");

    if (corpo.acao === "conectar") {
      // cria a instância na UazAPI (chave de administrador da plataforma) e guarda o token no cofre
      const criarInstancia = async () => {
        if (!temAdmin()) {
          throw new Falha("Falta configurar a chave de administrador da UazAPI na plataforma para criar o WhatsApp da Loja.", 503);
        }
        const nome = `malhete-${loja.slice(0, 8)}-${Date.now().toString(36)}`;
        const corpoNovo = { name: nome, systemName: "Sistema Malhete" };
        let nova: Record<string, unknown> | null = null;
        try {
          nova = await uazapi("/instance/init", { method: "POST", admin: true, body: corpoNovo });
        } catch (e) {
          const http = (e as { http?: number }).http;
          if (http !== 404 && http !== 405) throw e;
          nova = await uazapi("/instance/create", { method: "POST", admin: true, body: corpoNovo });
        }
        const inst = (nova?.instance ?? {}) as Record<string, unknown>;
        const token = (nova?.token ?? inst.token) as string | undefined;
        if (!token) throw new Falha("Não foi possível criar o WhatsApp da loja.", 502);
        await admin.rpc("whatsapp_salvar", { p_loja: loja, p_instancia: (nova?.name ?? inst.name ?? nome) as string, p_token: token });
        return (await credencialWhats(loja))!;
      };
      // 15/12/2026: com a chave da Evolution configurada, Loja nova e Loja ainda na UazAPI passam para a Evolution
      let c = await credencialWhats(loja);
      if (temEvolution() && (!c || !ehEvolution(c))) {
        await criarInstanciaEvolution(loja);
        c = (await credencialWhats(loja))!;
      }
      c ??= await criarInstancia();
      let atual;
      try {
        atual = await atualizarStatus(loja, c);
      } catch (e) {
        // instância apagada na UazAPI (ex.: troca de aparelho): cria outra e segue
        const http = (e as { http?: number }).http;
        if (http !== 401 && http !== 404) throw e;
        if (ehEvolution(c)) await criarInstanciaEvolution(loja);
        c = ehEvolution(c) ? (await credencialWhats(loja))! : await criarInstancia();
        atual = await atualizarStatus(loja, c);
      }
      await configurarWebhook(loja, c, SUPABASE_URL);
      if (atual.status === "conectado") return resposta({ ok: true, ...atual });
      const qr = await pedirConexao(c);
      await new Promise((r) => setTimeout(r, 1500));
      const depois = await atualizarStatus(loja, c);
      return resposta({ ok: true, ...depois, ...(qr && depois.status !== "conectado" ? qr : {}) });
    }

    if (corpo.acao === "desconectar") {
      const c = await credencialWhats(loja);
      if (c) {
        await desconectarInstancia(c).catch(() => null);
        await admin.rpc("whatsapp_atualizar", { p_loja: loja, p_status: "desconectado", p_numero: null, p_perfil: null, p_erro: null });
      }
      return resposta({ ok: true });
    }

    throw new Falha("Ação desconhecida.");
  } catch (e) {
    const f = e instanceof Falha ? e : new Falha("Erro inesperado no WhatsApp.", 500);
    if (!(e instanceof Falha)) console.error(e);
    return resposta({ erro: f.message }, f.status);
  }
});

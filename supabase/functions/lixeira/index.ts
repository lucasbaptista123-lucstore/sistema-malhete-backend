// Sistema Malhete: apaga do armazenamento o arquivo de item que já saiu de vez da Lixeira.
// Chamada pela rotina malhete-lixeira (x-cron-secret) e pelo app logo depois de "Apagar de vez" (usuário com login).
// Não recebe caminho nenhum: só apaga o que o banco já pôs na fila e que não tem mais dono.
import { admin, CORS, Falha, iguais, resposta, usuarioDe } from "../_shared/asaas.ts";

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  try {
    const segredo = Deno.env.get("CRON_SECRET") ?? "";
    const daRotina = segredo !== "" && iguais(req.headers.get("x-cron-secret") ?? "", segredo);
    if (!daRotina) {
      const { data: u } = await usuarioDe(req.headers.get("Authorization") ?? "").auth.getUser();
      if (!u.user) throw new Falha("Faça login.", 401);
    }
    const { data, error } = await admin.rpc("lixeira_arquivos_pendentes");
    if (error) throw error;
    const fila = (data ?? []) as { id: string; bucket: string; caminho: string }[];
    let apagados = 0;
    for (const bucket of new Set(fila.map((f) => f.bucket))) {
      const itens = fila.filter((f) => f.bucket === bucket);
      const r = await admin.storage.from(bucket).remove(itens.map((f) => f.caminho));
      if (r.error) throw r.error; // fica na fila; a rotina do dia seguinte tenta de novo
      const { error: e } = await admin.rpc("lixeira_arquivos_apagados", { p_ids: itens.map((f) => f.id) });
      if (e) throw e;
      apagados += itens.length;
    }
    return resposta({ ok: true, apagados });
  } catch (e) {
    if (e instanceof Falha) return resposta({ erro: e.message }, e.status);
    console.error("lixeira", e instanceof Error ? e.message : JSON.stringify(e));
    return resposta({ erro: "Não foi possível apagar o arquivo agora." }, 500);
  }
});

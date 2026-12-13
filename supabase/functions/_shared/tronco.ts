// Tronco de Beneficência: o PIX é pedido ao próprio Asaas (QR Code estático, sem cobrança antes). O Asaas recusa código
// PIX montado fora dele ("O banco de destino não pode processar o Pix agora", sessão de 13/11). O pagamento volta com o
// pixQrCodeId e o banco (asaas_espelhar_pagamento) lança no Tronco sozinho, anônimo.
import { admin, asaas, credencial } from "./asaas.ts";

/** Copia e cola do PIX desta contribuição, feito pelo Asaas. Nulo quando a Loja não usa o Asaas no Tronco. */
export async function qrTronco(contribId: string): Promise<string | null> {
  const { data: d } = await admin.rpc("tronco_qr_dados", { p_contrib: contribId });
  if (!d || !d.automatico || !d.chave) return null;
  if (d.pix_copia_cola) return String(d.pix_copia_cola);
  const c = await credencial(String(d.loja_id));
  const qr = await asaas(c, "/pix/qrCodes/static", { method: "POST", body: {
    addressKey: d.chave, value: Number(d.valor), description: "Tronco de Beneficência", format: "PAYLOAD",
    expirationSeconds: 7 * 86400, allowsMultiplePayments: false, externalReference: `tronco:${contribId}`,
  } });
  if (!qr?.payload || !qr?.id) throw new Error("O Asaas não devolveu o QR Code do PIX.");
  await admin.rpc("tronco_qr_guardar", { p_contrib: contribId, p_qr_id: String(qr.id), p_payload: String(qr.payload) });
  return String(qr.payload);
}

/**
 * Fim do prazo do QR das contas: 23:59:59 de Brasília do 7º dia (formato do Asaas "AAAA-MM-DD 23:59:59").
 * 12/12 (pedido do Lucas): era só até o fim do dia; quem pedia o PIX à noite e pagava no dia seguinte recebia recusa
 * do banco. O valor fica o do dia em que o QR foi gerado (a Loja abre mão dos juros desses dias).
 * 13/12 (0148): conta ainda sem multa (em dia ou na carência) faz o QR valer só até o último dia sem multa
 * (`ate`, AAAA-MM-DD, vem de pix_qr_titulos_dados.valido_ate); senão o QR de 250 pagava a mensalidade atrasada.
 */
function fimDoPrazo(dias = 7, ate?: string | null) {
  const brasilia = new Date(Date.now() - 3 * 3600_000 + dias * 86400_000);
  let dia = brasilia.toISOString().slice(0, 10);
  if (ate && /^\d{4}-\d{2}-\d{2}$/.test(ate) && ate < dia) dia = ate;
  return { asaas: `${dia} 23:59:59`, iso: `${dia}T23:59:59-03:00` };
}

/**
 * PIX de contas a receber (mensalidade e outras) pedido ao Asaas: QR estático com o valor do dia (multa e juros
 * inclusos), válido por 7 dias; o pagamento dá baixa nas contas pelo pixQrCodeId (pix_qr_baixar).
 * Nulo quando a Loja não usa o Asaas (o chamador monta o código na chave, como antes).
 */
export async function qrTitulos(
  loja: string, titulos: string[],
): Promise<{ payload: string; valor: number; expira: string } | null> {
  const { data: d } = await admin.rpc("pix_qr_titulos_dados", { p_loja: loja, p_titulos: titulos });
  if (!d || !d.automatico || !d.chave) return null;
  const valor = Number(d.total);
  if (!(valor > 0)) return null;
  const fim = fimDoPrazo(7, d.valido_ate ? String(d.valido_ate) : null);
  if (d.reaproveitar) return { payload: String(d.reaproveitar), valor, expira: fim.iso };
  const c = await credencial(loja);
  const qr = await asaas(c, "/pix/qrCodes/static", { method: "POST", body: {
    // o Asaas recusa descrição de QR com mais de 41 caracteres (05/12: "Taxa de Regularização Grande Oriente…" travou o PIX)
    addressKey: d.chave, value: valor, description: descricaoQr(String(d.descricao ?? "Conta da Loja")), format: "PAYLOAD",
    expirationDate: fim.asaas, allowsMultiplePayments: false,
  } });
  if (!qr?.payload || !qr?.id) throw new Error("O Asaas não devolveu o QR Code do PIX.");
  await admin.rpc("pix_qr_guardar", {
    p_id: String(qr.id), p_loja: loja, p_partes: d.partes, p_valor: valor, p_payload: String(qr.payload), p_expira: fim.iso,
  });
  return { payload: String(qr.payload), valor, expira: fim.iso };
}

/** Descrição aceita pelo Asaas no QR estático: no máximo 41 caracteres (corta na palavra e usa 40 para folga). */
export function descricaoQr(texto: string): string {
  const t = texto.replace(/\s+/g, " ").trim() || "Conta da Loja";
  if (t.length <= 40) return t;
  const corte = t.slice(0, 40);
  const espaco = corte.lastIndexOf(" ");
  return (espaco >= 20 ? corte.slice(0, espaco) : corte).trim();
}

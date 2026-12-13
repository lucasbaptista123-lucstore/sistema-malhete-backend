-- 0149 (13/12/2026): a visão das contas traz sem_encargos e diferenca_de (0148), para o app calcular o valor
-- atualizado igual ao banco e mostrar de onde veio a diferença de multa e juros. Colunas novas no fim; segue
-- security_invoker (RLS de titulos).
create or replace view public.titulos_situacao with (security_invoker = true) as
SELECT id,
    loja_id,
    natureza,
    descricao,
    categoria_id,
    centro_custo_id,
    favorecido_id,
    irmao_id,
    valor,
    valor_pago,
    vencimento,
    competencia,
    documento,
    observacoes,
    parcela,
    total_parcelas,
    grupo_id,
    origem,
    cancelado,
    motivo_cancelamento,
    criado_por,
    criado_em,
    atualizado_em,
    asaas_id,
    asaas_link,
    asaas_forma,
    asaas_status,
    (valor - valor_pago) AS saldo,
        CASE
            WHEN cancelado THEN 'cancelado'::text
            WHEN (valor_pago >= valor) THEN 'pago'::text
            WHEN (vencimento < CURRENT_DATE) THEN 'atrasado'::text
            WHEN (valor_pago > (0)::numeric) THEN 'parcial'::text
            ELSE 'aberto'::text
        END AS situacao,
    sem_encargos,
    diferenca_de
   FROM public.titulos t;

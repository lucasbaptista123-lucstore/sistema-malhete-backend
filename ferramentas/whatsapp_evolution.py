#!/usr/bin/env python3
"""Liga uma Loja do Malhete a uma instância JÁ conectada na Evolution (15/12/2026, a UazAPI caiu).

Lê o token da instância pela chave geral da Evolution (arquivo fora do git) e grava no cofre do banco por
whatsapp_salvar(..., 'evolution'); depois marca a Loja como conectada. O token não aparece na tela.

  python3 ferramentas/whatsapp_evolution.py <ref do projeto> <loja_id> <instância>
  python3 ferramentas/whatsapp_evolution.py voltar <ref> <loja_id>   -> só troca o provedor para uazapi
"""
import json, os, subprocess, sys, urllib.request

EVO = 'https://n8n-evolution-api.pgnars.easypanel.host'
CHAVE = '/Users/lucas/n8n lucstore/multitenant/evolution/chave-evolution.txt'
ENV = os.path.expanduser('~/sistema-malhete/.env.local')


def token_supabase():
    for l in open(ENV):
        if l.startswith('SUPABASE_ACCESS_TOKEN='):
            return l.split('=', 1)[1].strip().strip('"')


def sql(ref, q):
    req = urllib.request.Request(f'https://api.supabase.com/v1/projects/{ref}/database/query',
                                 data=json.dumps({'query': q}).encode(), method='POST',
                                 headers={'Authorization': 'Bearer ' + token_supabase(), 'Content-Type': 'application/json',
                                          'User-Agent': 'malhete-ferramentas'})
    return json.loads(urllib.request.urlopen(req, timeout=60).read().decode() or '[]')


lit = lambda s: "'" + str(s).replace("'", "''") + "'"

if sys.argv[1] == 'voltar':
    ref, loja = sys.argv[2], sys.argv[3]
    print(sql(ref, f"update public.integracoes_whatsapp set provedor = 'uazapi' where loja_id = {lit(loja)} returning loja_id, provedor"))
    sys.exit(0)
ref, loja, nome = sys.argv[1], sys.argv[2], sys.argv[3]
k = open(CHAVE).read().strip()
req = urllib.request.Request(f'{EVO}/instance/fetchInstances?instanceName={nome}', headers={'apikey': k})
inst = json.loads(urllib.request.urlopen(req, timeout=30).read().decode())
inst = inst[0] if isinstance(inst, list) else inst
assert inst.get('name') == nome and inst.get('token'), 'instância não achada'
numero = str(inst.get('ownerJid') or '').split('@')[0] or None
r = sql(ref, f"select public.whatsapp_salvar({lit(loja)}::uuid, {lit(nome)}, {lit(inst['token'])}, 'evolution') is not null as ok")
print('cofre:', r)
st = 'conectado' if inst.get('connectionStatus') == 'open' else 'desconectado'
sql(ref, f"select public.whatsapp_atualizar({lit(loja)}::uuid, {lit(st)}, {lit(numero) if numero else 'null'}, {lit(inst.get('profileName') or '')}, null)")
print(sql(ref, f"select instancia, status, provedor, numero from public.integracoes_whatsapp where loja_id = {lit(loja)}"))

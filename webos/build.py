#!/usr/bin/env python3
"""
Monta o TotoFlix.ipk para TV LG (webOS) sem o SDK da LG.

Um .ipk é um arquivo `ar` com três membros, nesta ordem: debian-binary,
control.tar.gz e data.tar.gz. O `ar` do GNU NÃO serve: o instalador do
webOS espera o cabeçalho que o ares-package escreve (modo 100644, nome
preenchido com espaço, sem barra no fim) e responde "Failed to extract
package" para qualquer outro. Por isso o cabeçalho é escrito à mão aqui.

O app é um "hosted web app": o pacote carrega só um index.html que
redireciona para a página no GitHub Pages. Isso tem duas vantagens:
  1. a chave da API do Drive continua valendo, porque a página segue
     sendo servida por victorgraus.github.io (a chave é restrita a esse
     domínio — um app com arquivos locais seria recusado com 403);
  2. atualizar o app é dar push no repositório; a TV não precisa
     reinstalar nada.
"""
import io, json, os, tarfile, time

AQUI    = os.path.dirname(os.path.abspath(__file__))
RAIZ    = os.path.dirname(AQUI)
APP_ID  = 'com.victorgraus.totoflix'
VERSAO  = '1.9.0'
TITULO  = 'TotoFlix'
VENDOR  = 'victorGraus'
BASE     = 'https://victorgraus.github.io/totoflix/?tv=1'

# Configuração opcional, para a TV já abrir pronta: webos/config.local.json
# com {"f": id da pasta, "k": chave do Drive, "t": chave do TMDB}.
# Esse arquivo NÃO vai para o repositório (ver .gitignore), e o .ipk gerado
# com ele carrega as suas chaves — não publique esse pacote.
# Vai no fragmento (#) de propósito: fragmento não é enviado ao servidor.
def _endereco():
    caminho = os.path.join(AQUI, 'config.local.json')
    if not os.path.exists(caminho):
        return BASE
    import base64
    cfg = json.load(open(caminho, encoding='utf-8'))
    dados = {k: cfg[k] for k in ('f', 'k', 't') if cfg.get(k)}

    # Jellyfin: o pacote leva o token que o servidor devolve, nunca a senha.
    # Assim, se o .ipk vazar, dá para revogar o acesso pelo painel do
    # Jellyfin em vez de trocar a senha da conta.
    if cfg.get('ju'):
        j = {'url': cfg['ju'].rstrip('/')}
        if cfg.get('jt'):
            j['token'] = cfg['jt']
            j['uid']   = cfg.get('jid', '')
            j['nome']  = cfg.get('jn', '')
        elif cfg.get('jn') and cfg.get('jp'):
            j.update(_entrar_jellyfin(j['url'], cfg['jn'], cfg['jp']))
        elif cfg.get('jn'):
            # Sem senha no pacote: a TV abre com endereço e usuário prontos
            # e pede só a senha, uma vez.
            j['user'] = cfg['jn']
        dados['j'] = j

    cru = json.dumps(dados, separators=(',', ':'))
    return BASE + '#cfg=' + base64.b64encode(cru.encode('utf-8')).decode('ascii')


def _entrar_jellyfin(url, usuario, senha):
    """Faz o login uma vez, na hora de empacotar, e guarda só o token."""
    import urllib.request
    corpo = json.dumps({'Username': usuario, 'Pw': senha}).encode('utf-8')
    req = urllib.request.Request(
        url + '/Users/AuthenticateByName', data=corpo, method='POST',
        headers={
            'Content-Type': 'application/json',
            'Authorization': ('MediaBrowser Client="TotoFlix", Device="TV", '
                              'DeviceId="totoflix-tv", Version="1.0"')
        })
    with urllib.request.urlopen(req, timeout=20) as r:
        d = json.load(r)
    print('  Jellyfin: autenticado como', d['User']['Name'])
    return {'token': d['AccessToken'], 'uid': d['User']['Id'], 'nome': d['User']['Name']}

ENDERECO = None   # definido no main(), depois que AQUI existe
SAIDA   = os.path.join(RAIZ, 'TotoFlix.ipk')

APPINFO = {
    "id": APP_ID,
    "version": VERSAO,
    "vendor": VENDOR,
    "type": "web",
    "main": "index.html",
    "title": TITULO,
    "icon": "icon.png",
    "largeIcon": "largeIcon.png",
    "iconColor": "#0b0b0f",
    "bgColor": "#0b0b0f",
    "uiRevision": 2,
    "disableBackHistoryAPI": True,
    "handlesRelaunch": True,
}

PACKAGEINFO = {
    "app": APP_ID,
    "id": APP_ID,
    "loc_name": TITULO,
    "package_format_version": 2,
    "vendor": VENDOR,
    "version": VERSAO,
}

REDIRECT_MODELO = """<!DOCTYPE html>
<html lang="pt-BR"><head><meta charset="utf-8">
<title>TotoFlix</title>
<style>
  html,body{margin:0;height:100%;background:#0b0b0f;color:#f2f2f5;
    font-family:sans-serif;display:flex;align-items:center;justify-content:center}
  .m{text-align:center}
  .m b{color:#e50914;font-size:40px;letter-spacing:1px}
  .m p{color:#9a9aa8;font-size:18px;margin-top:14px}
</style></head>
<body><div class="m"><b>TOTO</b><b style="color:#f2f2f5">FLIX</b>
<p id="s">carregando…</p></div>
<script>
  var destino = "__URL__";
  function ir(){ location.replace(destino); }
  // Se a TV demorar a ter rede, tenta de novo em vez de morrer numa tela branca.
  if (navigator.onLine === false) {
    document.getElementById('s').textContent = 'sem rede — tentando…';
    window.addEventListener('online', ir);
    setTimeout(ir, 4000);
  } else {
    setTimeout(ir, 150);
  }
</script></body></html>
"""


def redirect():
    return REDIRECT_MODELO.replace('__URL__', _endereco())


def cabecalho_ar(nome, tamanho, mtime):
    """Cabeçalho de 60 bytes no formato que o webOS aceita."""
    return (nome.ljust(16)[:16] +
            str(int(mtime)).ljust(12)[:12] +
            '0'.ljust(6) +            # uid
            '0'.ljust(6) +            # gid
            '100644'.ljust(8) +       # modo
            str(tamanho).ljust(10)[:10] +
            '`\n').encode('ascii')


def escreve_ar(destino, membros, mtime):
    with open(destino, 'wb') as f:
        f.write(b'!<arch>\n')
        for nome, dados in membros:
            f.write(cabecalho_ar(nome, len(dados), mtime))
            f.write(dados)
            if len(dados) % 2:        # membros têm tamanho par
                f.write(b'\n')


def tar_gz(itens, mtime):
    """itens: [(caminho, bytes ou None para diretório)]"""
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode='w:gz', format=tarfile.GNU_FORMAT) as tar:
        for caminho, dados in itens:
            info = tarfile.TarInfo(caminho)
            info.mtime = mtime
            info.uid = info.gid = 0
            info.uname = info.gname = 'root'
            if dados is None:
                info.type = tarfile.DIRTYPE
                info.mode = 0o755
                tar.addfile(info)
            else:
                info.type = tarfile.REGTYPE
                info.mode = 0o644
                info.size = len(dados)
                tar.addfile(info, io.BytesIO(dados))
    return buf.getvalue()


def main():
    mtime = int(time.time())
    base = 'usr/palm/applications/' + APP_ID

    icone  = open(os.path.join(AQUI, 'icon.png'), 'rb').read()
    grande = open(os.path.join(AQUI, 'largeIcon.png'), 'rb').read()
    appinfo = (json.dumps(APPINFO, indent=2, ensure_ascii=False) + '\n').encode('utf-8')
    indice  = redirect().encode('utf-8')
    pacote  = (json.dumps(PACKAGEINFO, indent=2, ensure_ascii=False) + '\n').encode('utf-8')

    itens = [
        ('usr', None), ('usr/palm', None), ('usr/palm/applications', None), (base, None),
        (base + '/appinfo.json', appinfo),
        (base + '/index.html',   indice),
        (base + '/icon.png',     icone),
        (base + '/largeIcon.png', grande),
        ('usr/palm/packages', None),
        ('usr/palm/packages/' + APP_ID, None),
        ('usr/palm/packages/' + APP_ID + '/packageinfo.json', pacote),
    ]
    data = tar_gz(itens, mtime)

    tamanho = sum(len(d) for _, d in itens if d)
    control = (
        'Package: ' + APP_ID + '\n'
        'Version: ' + VERSAO + '\n'
        'Section: misc\n'
        'Priority: optional\n'
        'Architecture: all\n'
        'Installed-Size: ' + str(tamanho) + '\n'
        'Maintainer: ' + VENDOR + '\n'
        'Description: ' + TITULO + ' - seus filmes e series do Google Drive\n'
        'webOS-Package-Format-Version: 2\n'
        'webOS-Packager-Version: 1.0\n'
    ).encode('utf-8')
    ctrl = tar_gz([('control', control)], mtime)

    escreve_ar(SAIDA, [
        ('debian-binary', b'2.0\n'),
        ('control.tar.gz', ctrl),
        ('data.tar.gz', data),
    ], mtime)
    com_chaves = os.path.exists(os.path.join(AQUI, 'config.local.json'))
    print('gerado:', SAIDA, os.path.getsize(SAIDA), 'bytes',
          '(com chaves embutidas — nao publique)' if com_chaves else '(sem chaves)')


if __name__ == '__main__':
    main()

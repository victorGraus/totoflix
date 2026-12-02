# TotoFlix

PWA pessoal que assiste aos filmes e séries de uma pasta do Google Drive.
Mesma arquitetura do TotoMusic: GitHub Pages, pasta pública como **Leitor**,
chave de API restrita ao domínio, tudo guardado só no aparelho.

## Publicar

1. Repositório público `totoflix`, branch `main`, GitHub Pages na pasta `/ (root)`.
2. Subir: `index.html`, `sw.js`, `manifest.webmanifest`, `icon-192.png`,
   `icon-512.png`, `apple-touch-icon.png`.
3. A chave de API do TotoMusic já serve: a restrição `victorgraus.github.io/*`
   vale para qualquer repositório do mesmo domínio.
4. Abrir o app, ir em ⚙ e preencher ID da pasta e chave.

## Organização da pasta no Drive

```
TotoFlix/
  Filmes/
    Nome do Filme (2026)/
      filme.mp4
      capa.jpg                 (ou poster/cover/folder/front)
      filme.pt.srt             (opcional)
  Séries/
    Nome da Série/
      poster.jpg
      Temporada 1/
        Serie.S01E01.mp4
```

Regra: **a pasta é a unidade.** Nada é agrupado por metadado da internet.
Vídeo solto numa categoria vira um título com o nome do arquivo.
Gênero é escolhido por você no detalhe do título, nunca detectado.

## Sinopse (TMDB, opcional)

Em ⚙ há um campo para o TMDB (grátis, `themoviedb.org` → Configurações → API).
Aquela página mostra dois valores e **os dois servem**: a "Chave da API"
(32 caracteres hex, que o app põe na URL) ou o "Token de Leitura da API"
(JWT longo, que o app manda no cabeçalho `Authorization: Bearer`). Com ela o app mostra sinopse em pt-BR, nota, duração,
gêneros, elenco e usa o fundo do TMDB no destaque e no detalhe.

São dois pedidos por título (busca + detalhe), guardados no aparelho para
sempre, em fila de dois por vez com recuo em 429. Sem a chave, tudo funciona
igual, só sem sinopse.

A imagem que você põe na pasta (`capa.jpg`) **sempre** tem prioridade sobre o
pôster do TMDB.

O nome da pasta nem sempre é o título do catálogo, então a busca tenta vários
candidatos em ordem: nome da pasta com e sem ano, nome tirado do arquivo
(que costuma estar certo quando a pasta tem erro de digitação) e versões
encurtadas. Um resultado só é aceito se o ano bater ou se as palavras baterem
em pelo menos 60%. Se ainda assim errar, o detalhe tem "não é este título" e
um campo para você escrever o nome e buscar de novo.

## Formatos

O app não decide por extensão: ele tenta tocar e deixa o navegador recusar.
O que for recusado fica marcado como "não tocou" **naquele aparelho**, e o
detalhe tem um botão para tentar de novo.

- **MKV toca no Chrome** quando os codecs de dentro são suportados. Não toca
  no Safari nem no iPhone.
- Áudio **AC-3, E-AC-3 (DDP), Atmos e DTS** não tocam no Chrome em nenhum
  container. Áudio AAC toca em tudo.
- **HEVC/H.265** depende do decodificador do aparelho: o Chrome no Windows
  costuma tocar com aceleração de hardware; o iPhone toca.
- **H.264 + AAC em MP4** é o único combo que toca em todo lugar.

Para converter sem reencodar o vídeo (rápido, sem perda de imagem):

```
ffmpeg -i entrada.mkv -map 0:v:0 -map 0:a:0 -c:v copy -c:a aac -b:a 192k \
       -movflags +faststart saida.mp4
```

`-movflags +faststart` é obrigatório: sem ele o seek por `Range` não funciona.
Se o vídeo também precisar virar H.264: `-c:v h264_nvenc -preset p5 -cq 23`.

## Limites herdados do TotoMusic

- O Google bloqueia a rede por IP com muitos downloads do Drive. O app faz o
  mínimo: um pedido por pasta na sincronização, e o stream do vídeo. Pôster é
  a miniatura pública (`drive.google.com/thumbnail`), usada sem download.
- O service worker **não** intercepta mídia: o Safari não refaz essa
  requisição dentro do worker.
- Não existe download para assistir offline. Filme não cabe no Cache Storage.
- No iPhone a instalação é só por Safari → Compartilhar → Adicionar à Tela de Início.

## App para TV LG (webOS)

`TotoFlix.ipk` instala o app na TV. Ele é um **hosted web app**: o pacote
carrega um `index.html` que redireciona para
`victorgraus.github.io/totoflix/?tv=1`.

Por que hospedado e não com os arquivos dentro do pacote: a chave da API do
Drive é restrita ao domínio `victorgraus.github.io`. Um app com arquivos
locais tem outra origem e o Google recusaria tudo com 403. Assim a chave
atual continua valendo, e atualizar o app é só dar push — a TV não precisa
reinstalar nada.

Para gerar de novo (não precisa do SDK da LG):

```
python3 webos/build.py
```

O `ar` do GNU não serve aqui: o instalador do webOS espera o cabeçalho que o
ares-package escreve (modo 100644, nome preenchido com espaço, sem barra no
fim) e recusa o resto com "Failed to extract package". Por isso o script
escreve o cabeçalho à mão.

### Modo TV

Liga sozinho em webOS/SmartTV, ou com `?tv=1` no endereço: tipos e cartazes
maiores, abas no topo, foco bem visível, navegação espacial pelas setas do
controle, Enter para abrir, botão Voltar (keyCode 461) para voltar, e no
player as setas avançam e voltam 10 s.
